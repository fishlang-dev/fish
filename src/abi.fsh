// Stable ABI (v1) prebuilt package format, layout computation, shim/binding code generation,
// and strict manifest + checksum validation for prebuilt Fish libraries.
import { createHash } from "std:crypto";
import { existsSync, readFileSync } from "std:fs";
import { dirname, join, relative } from "std:path";
import { VERSION } from "./commands.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type ClassNode,
  type Func,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import {
  hostTriple,
  isBareMetal,
  isUnikernel,
  isWasm,
  isWindows,
  type Target,
} from "./target.fsh";

export const ABI_VERSION: u32 = 1;
export const ABI_FORMAT: string = "fish-abi-v1";
export const ABI_MANIFEST_EXT: string = ".fshabi.json";
export const ABI_SYMBOL_PREFIX: string = "fishabi1_";

export type AbiLinkKind = "static" | "shared";

export type AbiFieldLayout = {
  name: string;
  type: string;
  offset: usize;
  size: usize;
  align: usize;
};

export type AbiStructLayout = {
  name: string;
  frozen: boolean;
  size: usize;
  align: usize;
  fields: AbiFieldLayout[];
};

export type AbiParamSpec = {
  name: string;
  type: string;
};

export type AbiFunctionSpec = {
  name: string;
  symbol: string;
  params: AbiParamSpec[];
  returns: string;
  throws: boolean;
  errorType: string;
  signatureHash: string;
};

export type AbiArtifactChecksums = {
  algorithm: string;
  library: string;
  interface: string;
};

export type AbiManifest = {
  format: string;
  abiVersion: u32;
  compilerVersion: string;
  packageName: string;
  packageVersion: string;
  target: string;
  linkKind: AbiLinkKind;
  libraryFile: string;
  versionSymbol: string;
  fingerprintSymbol: string;
  freeSymbol: string;
  interfaceFingerprint: string;
  types: AbiStructLayout[];
  functions: AbiFunctionSpec[];
  checksums: AbiArtifactChecksums;
};

export type AbiValidationResult =
  | { ok: true; manifest: AbiManifest; libraryPath: string }
  | { ok: false; code: string; message: string };

export type AbiStructOrigin = {
  name: string;
  isClass: boolean;
  frozen: boolean;
};

export type AbiExtractedSurface = {
  types: AbiStructLayout[];
  origins: AbiStructOrigin[];
  functions: AbiFunctionSpec[];
};

const SCALAR_TYPES: string[] = [
  "boolean",
  "i8",
  "i16",
  "i32",
  "i64",
  "u8",
  "u16",
  "u32",
  "u64",
  "isize",
  "usize",
  "f32",
  "f64",
];

// Validates that a package name is safe for paths, symbols, and generated Fish code.
export function isSafePackageName(name: string): boolean {
  if (name.length === 0 || name.length > 128) return false;
  if (name.includes("..")) return false;
  return /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(name);
}

// Validates that a package version string contains only safe semver-like characters.
export function isSafePackageVersion(ver: string): boolean {
  if (ver.length === 0 || ver.length > 64) return false;
  return /^[A-Za-z0-9][A-Za-z0-9._+-]*$/.test(ver);
}

// Validates that a libraryFile entry is a bare filename with no path traversal or flags.
export function isSafeLibraryFilename(name: string): boolean {
  if (name.length === 0 || name.length > 255) return false;
  if (name.includes("..")) return false;
  return /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(name);
}

// Validates a strict ASCII identifier for types, fields, functions, and parameters.
export function isSafeAsciiIdent(name: string): boolean {
  if (name.length === 0 || name.length > 128) return false;
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name);
}

function isSafeHex64(s: string): boolean {
  return /^[0-9a-f]{64}$/.test(s);
}

function isSafeFingerprintHex(s: string): boolean {
  return /^[0-7][0-9a-f]{15}$/.test(s);
}

function hexByte(code: i64): string {
  const digits = "0123456789abcdef";
  const hi = (code >> 4) & 15;
  const lo = code & 15;
  return `${digits.slice(hi, hi + 1)}${digits.slice(lo, lo + 1)}`;
}

// Injectively encodes an ASCII string into [A-Za-z0-9]+ using 'Z' as an escape prefix.
// The output never contains '_', so '_' is an unambiguous delimiter in mangled symbols.
export function encodeManglePart(name: string): string {
  let out = "";
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    const isUpper = c >= 65 && c <= 89; // A-Y (Z = 90 is reserved as escape)
    const isLower = c >= 97 && c <= 122;
    const isDigit = c >= 48 && c <= 57;
    if (isUpper || isLower || isDigit) {
      out += name.slice(i as i64, (i + 1) as i64);
    } else {
      out += `Z${hexByte(c as i64)}`;
    }
  }
  return out;
}

export function mangleAbiSymbol(pkgName: string, itemName: string): string {
  return `${ABI_SYMBOL_PREFIX}fn_${encodeManglePart(pkgName)}_${encodeManglePart(itemName)}`;
}

export function mangleVersionSymbol(pkgName: string): string {
  return `${ABI_SYMBOL_PREFIX}meta_${encodeManglePart(pkgName)}_version`;
}

export function mangleFingerprintSymbol(pkgName: string): string {
  return `${ABI_SYMBOL_PREFIX}meta_${encodeManglePart(pkgName)}_fingerprint`;
}

export function mangleFreeSymbol(pkgName: string): string {
  return `${ABI_SYMBOL_PREFIX}meta_${encodeManglePart(pkgName)}_free`;
}

// Resolves a target's canonical triple, falling back to the current host triple.
export function resolvedAbiTriple(target: Ref<Target>): string {
  if (target.triple !== "") return target.triple.clone();
  return hostTriple() ?? `${process.arch}-${process.platform}`;
}

// Pointer width in bytes for the target triple.
export function pointerWidthForTriple(triple: string): usize {
  if (isWasm(triple) || isBareMetal(triple)) return 4;
  if (triple.startsWith("i686-") || triple.startsWith("armv7")) return 4;
  return 8;
}

// Validates mutual-exclusion rules for `--prebuilt` and `--lib=prebuilt|prebuilt-shared`.
export function validatePrebuiltBuildFlags(
  libName: string | undefined,
  prebuiltPaths: Ref<string[]>,
  targetName: string | undefined,
  appMode: boolean,
  mobileMode: boolean,
  pythonMode: boolean,
  pgExtMode: boolean,
  npmMode: boolean,
  addonMode: boolean,
): string | undefined {
  const isPrebuiltLib =
    libName === "prebuilt" || libName === "prebuilt-shared";
  if (prebuiltPaths.length > 0) {
    if (appMode)
      return "fishc build: '--prebuilt' cannot be combined with '--app'";
    if (mobileMode)
      return "fishc build: '--prebuilt' cannot be combined with '--mobile'";
    if (pythonMode)
      return "fishc build: '--prebuilt' cannot be combined with '--python'";
    if (pgExtMode)
      return "fishc build: '--prebuilt' cannot be combined with '--pg-extension'";
    if (npmMode)
      return "fishc build: '--prebuilt' cannot be combined with '--npm'";
    if (addonMode)
      return "fishc build: '--prebuilt' cannot be combined with '--addon'";
    if (libName !== undefined)
      return "fishc build: '--prebuilt' cannot be combined with '--lib'";
    if (targetName !== undefined) {
      if (targetName === "js")
        return "fishc build: '--prebuilt' cannot be combined with '--target js'";
      if (isWasm(targetName))
        return `fishc build: '--prebuilt' cannot be combined with '--target ${targetName}'`;
      if (isBareMetal(targetName))
        return `fishc build: '--prebuilt' cannot be combined with bare-metal target '${targetName}'`;
      if (isUnikernel(targetName))
        return `fishc build: '--prebuilt' cannot be combined with unikernel target '${targetName}'`;
    }
  }
  if (isPrebuiltLib && targetName !== undefined) {
    if (targetName === "js")
      return `fishc build: '--lib=${libName!}' cannot be combined with '--target js'`;
    if (isWasm(targetName))
      return `fishc build: '--lib=${libName!}' cannot be combined with '--target ${targetName}'`;
    if (isBareMetal(targetName))
      return `fishc build: '--lib=${libName!}' cannot be combined with bare-metal target '${targetName}'`;
    if (isUnikernel(targetName))
      return `fishc build: '--lib=${libName!}' cannot be combined with unikernel target '${targetName}'`;
    if (isWindows(targetName))
      return `fishc build: '--lib=${libName!}' is not supported for Windows target '${targetName}' yet`;
  }
  return undefined;
}

// Computes SHA-256 hex digest of a UTF-8 string.
export function sha256Text(text: string): string {
  return createHash("sha256").update(text).digest("hex");
}

// Computes SHA-256 hex digest of a file's raw bytes.
/** @throws {IoError} */
export function sha256File(path: string): string {
  const bytes = readFileSync(path);
  return createHash("sha256").update(bytes).digest("hex");
}

// Returns a 63-bit hex fingerprint (top bit cleared so it always fits safely as an integer literal).
export function fingerprintFromHex(hexDigest: string): string {
  const raw = hexDigest.slice(0, 16);
  if (raw.length < 16) return "0000000000000001";
  const firstCode = raw.charCodeAt(0);
  let nibble: i64 = 0;
  if (firstCode >= 48 && firstCode <= 57) nibble = (firstCode as i64) - 48;
  else if (firstCode >= 97 && firstCode <= 102)
    nibble = (firstCode as i64) - 87;
  else if (firstCode >= 65 && firstCode <= 70)
    nibble = (firstCode as i64) - 55;
  const masked = nibble & 7;
  const digits = "0123456789abcdef";
  const lead = digits.slice(masked, masked + 1);
  return `${lead}${raw.slice(1)}`;
}

function alignUp(offset: usize, align: usize): usize {
  if (align <= 1) return offset;
  const rem = offset % align;
  return rem === 0 ? offset : offset + (align - rem);
}

// Size and alignment of a canonical ABI type descriptor.
export function abiTypeSizeAlign(
  typeDesc: string,
  structs: Ref<Map<string, AbiStructLayout>>,
  ptrSize: usize,
): [usize, usize] {
  if (typeDesc === "boolean" || typeDesc === "i8" || typeDesc === "u8")
    return [1, 1];
  if (typeDesc === "i16" || typeDesc === "u16") return [2, 2];
  if (typeDesc === "i32" || typeDesc === "u32" || typeDesc === "f32")
    return [4, 4];
  if (typeDesc === "i64" || typeDesc === "u64" || typeDesc === "f64")
    return [8, 8];
  if (typeDesc === "isize" || typeDesc === "usize") return [ptrSize, ptrSize];
  if (typeDesc === "string") return [ptrSize * 2, ptrSize];
  if (typeDesc.startsWith("struct:")) {
    const sName = typeDesc.slice(7);
    const found = structs.get(sName);
    if (found !== undefined) return [found!.size, found!.align];
  }
  return [ptrSize, ptrSize];
}

// Computes canonical C-compatible struct layout with natural alignment and tail padding.
export function computeStructLayout(
  name: string,
  fields: Ref<{ name: string; type: string }[]>,
  structs: Ref<Map<string, AbiStructLayout>>,
  frozen: boolean,
  ptrSize: usize,
): AbiStructLayout {
  let offset: usize = 0;
  let maxAlign: usize = 1;
  let laidOut: AbiFieldLayout[] = [];
  for (const f of fields) {
    const [sz, al] = abiTypeSizeAlign(f.type, structs, ptrSize);
    if (al > maxAlign) maxAlign = al;
    offset = alignUp(offset, al);
    laidOut.push({
      name: f.name.clone(),
      type: f.type.clone(),
      offset,
      size: sz,
      align: al,
    });
    offset += sz;
  }
  const totalSize = offset === 0 ? 1 : alignUp(offset, maxAlign);
  return {
    name: name.clone(),
    frozen,
    size: totalSize,
    align: maxAlign,
    fields: laidOut,
  };
}

// Computes the deterministic signature hash for one function and its referenced struct layouts.
export function computeSignatureHash(
  fnSpec: Ref<AbiFunctionSpec>,
  types: Ref<AbiStructLayout[]>,
): string {
  let parts: string[] = [
    `fn:${fnSpec.name}`,
    `sym:${fnSpec.symbol}`,
    `ret:${fnSpec.returns}`,
    `throws:${fnSpec.throws ? fnSpec.errorType : "none"}`,
  ];
  for (const p of fnSpec.params) {
    parts.push(`param:${p.name}:${p.type}`);
  }
  let referenced = new Set<string>();
  const collect = (t: string): void => {
    const inner = t.startsWith("nullable:") ? t.slice(9) : t;
    if (!inner.startsWith("struct:")) return;
    const sName = inner.slice(7);
    if (referenced.has(sName)) return;
    referenced.add(sName);
    for (const st of types) {
      if (st.name === sName) {
        for (const f of st.fields) collect(f.type);
        break;
      }
    }
  };
  for (const p of fnSpec.params) collect(p.type);
  collect(fnSpec.returns);
  for (const st of types) {
    if (!referenced.has(st.name)) continue;
    parts.push(
      `struct:${st.name}:${st.frozen ? "frozen" : "resilient"}:${st.size}:${st.align}`,
    );
    for (const f of st.fields) {
      parts.push(`field:${f.name}:${f.type}:${f.offset}:${f.size}:${f.align}`);
    }
  }
  return sha256Text(parts.join("|")).slice(0, 16);
}

// Builds a deterministic canonical string over ABI metadata, symbols, types, and functions.
export function canonicalInterfaceString(
  abiVersion: u32,
  target: string,
  packageName: string,
  linkKind: string,
  versionSymbol: string,
  fingerprintSymbol: string,
  freeSymbol: string,
  types: Ref<AbiStructLayout[]>,
  functions: Ref<AbiFunctionSpec[]>,
): string {
  let lines: string[] = [
    `format=${ABI_FORMAT}`,
    `abi=${abiVersion}`,
    `target=${target}`,
    `pkg=${packageName}`,
    `kind=${linkKind}`,
    `vsym=${versionSymbol}`,
    `fsym=${fingerprintSymbol}`,
    `freesym=${freeSymbol}`,
  ];
  for (const st of types) {
    lines.push(
      `T:${st.name}:${st.frozen ? "1" : "0"}:${st.size}:${st.align}`,
    );
    for (const f of st.fields) {
      lines.push(`F:${f.name}:${f.type}:${f.offset}:${f.size}:${f.align}`);
    }
  }
  for (const fn of functions) {
    let ps: string[] = [];
    for (const p of fn.params) ps.push(`${p.name}:${p.type}`);
    lines.push(
      `FN:${fn.name}:${fn.symbol}:(${ps.join(",")}):${fn.returns}:${fn.throws ? fn.errorType : ""}`,
    );
  }
  return lines.join("\n");
}

function isScalar(name: string): boolean {
  return SCALAR_TYPES.includes(name);
}

function hasCDecorator(cls: Ref<ClassNode>): boolean {
  if (cls.derives !== undefined && cls.derives!.includes("C")) return true;
  for (const d of cls.decorators) {
    if (d.kind === "ident" && d.name === "c") return true;
  }
  return false;
}

function fieldNameOf(m: Ref<ClassMember>): string | undefined {
  if (m.kind !== "field") return undefined;
  if (typeof m.name === "string") return m.name.clone();
  return undefined;
}

function memberPropName(m: Ref<TypeMember>): string | undefined {
  if (m.kind !== "property") return undefined;
  if (typeof m.name === "string") return m.name.clone();
  return undefined;
}

type RawDecl =
  | { kind: "alias"; name: string; exported: boolean; node: TypeNode }
  | { kind: "interface"; name: string; exported: boolean; members: TypeMember[] }
  | {
      kind: "class";
      name: string;
      exported: boolean;
      frozen: boolean;
      members: ClassMember[];
    };

class AbiSurfaceExtractor {
  ptrSize: usize;
  decls: Map<string, RawDecl>;
  structMap: Map<string, AbiStructLayout> = new Map();
  structOrder: string[] = [];
  originMap: Map<string, AbiStructOrigin> = new Map();
  visiting: Set<string> = new Set();

  constructor(ptrSize: usize, decls: Map<string, RawDecl>) {
    this.ptrSize = ptrSize;
    this.decls = decls;
  }

  resolveType(
    this: Mut<this>,
    node: Ref<TypeNode>,
    allowNullable: boolean,
  ): string throws Error {
    if (node.kind === "ref" && node.args.length === 0) {
      if (node.name === "void") return "void";
      if (node.name === "string") return "string";
      if (isScalar(node.name)) return node.name.clone();
      const decl = this.decls.get(node.name);
      if (decl === undefined) {
        throw new Error(
          `stable ABI: unsupported or unknown type '${node.name}'`,
        );
      }
      if (decl.kind === "alias") {
        if (decl.node.kind === "object") {
          if (!decl.exported) {
            throw new Error(
              `stable ABI: struct '${decl.name}' must be exported to cross the ABI boundary`,
            );
          }
          this.ensureStructFromMembers(
            decl.name,
            decl.node.members,
            false,
            false,
          );
          return `struct:${decl.name}`;
        }
        return this.resolveType(decl.node, allowNullable);
      }
      if (decl.kind === "interface") {
        if (!decl.exported) {
          throw new Error(
            `stable ABI: interface '${decl.name}' must be exported to cross the ABI boundary`,
          );
        }
        this.ensureStructFromMembers(decl.name, decl.members, false, false);
        return `struct:${decl.name}`;
      }
      if (!decl.exported) {
        throw new Error(
          `stable ABI: class '${decl.name}' must be exported to cross the ABI boundary`,
        );
      }
      this.ensureStructFromClass(decl.name, decl.members, decl.frozen);
      return `struct:${decl.name}`;
    }
    if (node.kind === "ref" && node.name === "Ref" && node.args.length === 1) {
      return this.resolveType(node.args[0]!, allowNullable);
    }
    if (
      node.kind === "ref" &&
      node.name === "Option" &&
      node.args.length === 1
    ) {
      if (!allowNullable) {
        throw new Error("stable ABI: nested nullable types are not supported");
      }
      const inner = this.resolveType(node.args[0]!, false);
      if (inner === "void") {
        throw new Error("stable ABI: nullable void is not supported");
      }
      return `nullable:${inner}`;
    }
    if (node.kind === "union") {
      let hasNull = false;
      let nonNull: TypeNode[] = [];
      for (const m of node.types) {
        if (
          (m.kind === "ref" && m.name === "null" && m.args.length === 0) ||
          (m.kind === "literal" && m.value.kind === "null")
        ) {
          hasNull = true;
        } else {
          nonNull.push(m.clone());
        }
      }
      if (hasNull && nonNull.length === 1) {
        if (!allowNullable) {
          throw new Error(
            "stable ABI: nested nullable types are not supported",
          );
        }
        const inner = this.resolveType(nonNull[0]!, false);
        if (inner === "void") {
          throw new Error("stable ABI: nullable void is not supported");
        }
        return `nullable:${inner}`;
      }
      throw new Error(
        "stable ABI: only nullable unions (T | null) are supported across the ABI boundary",
      );
    }
    throw new Error(
      `stable ABI: unsupported type construct '${node.kind}' in exported signature`,
    );
  }

  ensureStructFromMembers(
    this: Mut<this>,
    name: string,
    members: Ref<TypeMember[]>,
    frozen: boolean,
    isClass: boolean,
  ): void throws Error {
    if (this.structMap.has(name)) return;
    if (this.visiting.has(name)) {
      throw new Error(
        `stable ABI: recursive struct '${name}' cannot cross the value ABI directly`,
      );
    }
    this.visiting.add(name);
    let fields: { name: string; type: string }[] = [];
    for (const m of members) {
      if (m.kind !== "property") {
        throw new Error(
          `stable ABI: struct '${name}' can only contain data fields`,
        );
      }
      if (m.optional) {
        throw new Error(
          `stable ABI: optional field in struct '${name}' is not supported; use 'T | null' or explicit fields`,
        );
      }
      const fName = memberPropName(m);
      if (fName === undefined || m.type === undefined) {
        throw new Error(`stable ABI: invalid field in struct '${name}'`);
      }
      if (!isSafeAsciiIdent(fName)) {
        throw new Error(
          `stable ABI: field name '${fName}' in struct '${name}' is not a valid ASCII identifier`,
        );
      }
      const fType = this.resolveType(m.type!, false);
      if (fType === "void") {
        throw new Error(
          `stable ABI: field '${fName}' in struct '${name}' cannot be void`,
        );
      }
      fields.push({ name: fName, type: fType });
    }
    const layout = computeStructLayout(
      name,
      fields,
      this.structMap,
      frozen,
      this.ptrSize,
    );
    this.structMap.set(name, layout);
    this.structOrder.push(name.clone());
    this.originMap.set(name, { name: name.clone(), isClass, frozen });
    this.visiting.delete(name);
  }

  ensureStructFromClass(
    this: Mut<this>,
    name: string,
    members: Ref<ClassMember[]>,
    frozen: boolean,
  ): void throws Error {
    if (this.structMap.has(name)) return;
    if (this.visiting.has(name)) {
      throw new Error(
        `stable ABI: recursive class '${name}' cannot cross the value ABI directly`,
      );
    }
    this.visiting.add(name);
    let fields: { name: string; type: string }[] = [];
    for (const m of members) {
      if (m.kind === "constructor" && m.params.length > 0) {
        throw new Error(
          `stable ABI: class '${name}' with constructor parameters cannot cross the value ABI; use a type/interface or a parameterless class`,
        );
      }
      if (m.kind !== "field") continue;
      const fName = fieldNameOf(m);
      if (fName === undefined || m.type === undefined) {
        throw new Error(
          `stable ABI: class '${name}' field must have an explicit type annotation`,
        );
      }
      if (!isSafeAsciiIdent(fName)) {
        throw new Error(
          `stable ABI: field name '${fName}' in class '${name}' is not a valid ASCII identifier`,
        );
      }
      const fType = this.resolveType(m.type!, false);
      if (fType === "void") {
        throw new Error(
          `stable ABI: field '${fName}' in class '${name}' cannot be void`,
        );
      }
      fields.push({ name: fName, type: fType });
    }
    const layout = computeStructLayout(
      name,
      fields,
      this.structMap,
      frozen,
      this.ptrSize,
    );
    this.structMap.set(name, layout);
    this.structOrder.push(name.clone());
    this.originMap.set(name, { name: name.clone(), isClass: true, frozen });
    this.visiting.delete(name);
  }
}

// Parses a Fish library source file and extracts its stable-ABI exported functions and struct layouts.
/** @throws {Error} */
export function extractAbiSurface(
  src: string,
  pkgName: string,
  targetTriple: string,
): AbiExtractedSurface {
  if (!isSafePackageName(pkgName)) {
    throw new Error(
      `stable ABI: invalid package name '${pkgName}' (must match [A-Za-z0-9][A-Za-z0-9._-]*)`,
    );
  }
  let ids: Ids = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(src, ids);
  } catch (e) {
    throw new Error(
      `stable ABI: parse error: ${(e as { message: string }).message}`,
    );
  }
  const ptrSize = pointerWidthForTriple(targetTriple);

  let decls = new Map<string, RawDecl>();
  let exportedFuncs: Func[] = [];

  for (const stmt of program) {
    const isExported = stmt.kind === "export";
    const inner: Ref<Stmt> = stmt.kind === "export" ? stmt.body : stmt;
    if (inner.kind === "typeAlias" && inner.typeParams.length === 0) {
      decls.set(inner.name, {
        kind: "alias",
        name: inner.name.clone(),
        exported: isExported,
        node: inner.type.clone(),
      });
    } else if (inner.kind === "interface" && inner.typeParams.length === 0) {
      decls.set(inner.name, {
        kind: "interface",
        name: inner.name.clone(),
        exported: isExported,
        members: inner.members.clone(),
      });
    } else if (
      inner.kind === "class" &&
      inner.name !== undefined &&
      inner.typeParams.length === 0
    ) {
      decls.set(inner.name!, {
        kind: "class",
        name: inner.name!.clone(),
        exported: isExported,
        frozen: hasCDecorator(inner),
        members: inner.members.clone(),
      });
    }
    if (stmt.kind === "export" && stmt.body.kind === "function") {
      exportedFuncs.push(stmt.body.clone());
    }
  }

  if (exportedFuncs.length === 0) {
    throw new Error(
      `stable ABI package '${pkgName}' has no exported functions`,
    );
  }

  let extractor = new AbiSurfaceExtractor(ptrSize, decls);

  let functions: AbiFunctionSpec[] = [];
  for (const fn of exportedFuncs) {
    if (!isSafeAsciiIdent(fn.name)) {
      throw new Error(
        `stable ABI: exported function name '${fn.name}' is not a valid ASCII identifier`,
      );
    }
    if (fn.typeParams.length > 0) {
      throw new Error(
        `stable ABI: generic export '${fn.name}' is not supported yet`,
      );
    }
    if (fn.async) {
      throw new Error(
        `stable ABI: async export '${fn.name}' is not supported yet`,
      );
    }
    if (fn.generator) {
      throw new Error(
        `stable ABI: generator export '${fn.name}' is not supported`,
      );
    }
    let params: AbiParamSpec[] = [];
    for (const p of fn.params) {
      if (p.pattern.kind !== "ident") {
        throw new Error(
          `stable ABI: destructured parameter in '${fn.name}' is not supported`,
        );
      }
      if (!isSafeAsciiIdent(p.pattern.name)) {
        throw new Error(
          `stable ABI: parameter name '${p.pattern.name}' of '${fn.name}' is not a valid ASCII identifier`,
        );
      }
      if (p.type === undefined) {
        throw new Error(
          `stable ABI: parameter '${p.pattern.name}' of '${fn.name}' must have an explicit type annotation`,
        );
      }
      const pType = extractor.resolveType(p.type!, true);
      if (pType === "void") {
        throw new Error(
          `stable ABI: parameter '${p.pattern.name}' of '${fn.name}' cannot be void`,
        );
      }
      params.push({ name: p.pattern.name.clone(), type: pType });
    }
    const returns =
      fn.returnType !== undefined
        ? extractor.resolveType(fn.returnType!, true)
        : "void";
    const throws = fn.throws !== undefined;
    let errorType = "";
    if (throws) {
      const tn: Ref<TypeNode> = fn.throws!;
      errorType =
        tn.kind === "ref" && isSafeAsciiIdent(tn.name)
          ? tn.name.clone()
          : "Error";
    }
    functions.push({
      name: fn.name.clone(),
      symbol: mangleAbiSymbol(pkgName, fn.name),
      params,
      returns,
      throws,
      errorType,
      signatureHash: "",
    });
  }

  functions.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));

  let types: AbiStructLayout[] = [];
  let origins: AbiStructOrigin[] = [];
  for (const name of extractor.structOrder) {
    types.push(extractor.structMap.get(name)!);
    origins.push(extractor.originMap.get(name)!);
  }
  for (let i: usize = 0; i < functions.length; i++) {
    functions[i]!.signatureHash = computeSignatureHash(functions[i]!, types);
  }

  return { types, origins, functions };
}

// Builds an AbiManifest from an extracted surface and compiled library metadata.
export function createAbiManifest(
  pkgName: string,
  pkgVersion: string,
  targetTriple: string,
  linkKind: AbiLinkKind,
  libraryFile: string,
  librarySha256: string,
  surface: Ref<AbiExtractedSurface>,
): AbiManifest {
  const versionSymbol = mangleVersionSymbol(pkgName);
  const fingerprintSymbol = mangleFingerprintSymbol(pkgName);
  const freeSymbol = mangleFreeSymbol(pkgName);
  const canonical = canonicalInterfaceString(
    ABI_VERSION,
    targetTriple,
    pkgName,
    linkKind,
    versionSymbol,
    fingerprintSymbol,
    freeSymbol,
    surface.types,
    surface.functions,
  );
  const ifaceHash = sha256Text(canonical);
  const fingerprint = fingerprintFromHex(ifaceHash);
  return {
    format: ABI_FORMAT,
    abiVersion: ABI_VERSION,
    compilerVersion: VERSION,
    packageName: pkgName.clone(),
    packageVersion: pkgVersion.clone(),
    target: targetTriple.clone(),
    linkKind,
    libraryFile: libraryFile.clone(),
    versionSymbol,
    fingerprintSymbol,
    freeSymbol,
    interfaceFingerprint: fingerprint,
    types: surface.types.clone(),
    functions: surface.functions.clone(),
    checksums: {
      algorithm: "sha256",
      library: librarySha256.clone(),
      interface: ifaceHash,
    },
  };
}

// Serializes an AbiManifest to formatted JSON.
export function serializeAbiManifest(manifest: Ref<AbiManifest>): string {
  return `${JSON.stringify(manifest, undefined, 2)}\n`;
}

// Parses and structurally checks an AbiManifest JSON string.
export function parseAbiManifest(
  jsonText: string,
):
  | { ok: true; manifest: AbiManifest }
  | { ok: false; code: string; message: string } {
  try {
    const parsed = JSON.parse<AbiManifest>(jsonText);
    if (
      parsed.format === "" ||
      parsed.packageName === "" ||
      parsed.target === "" ||
      parsed.libraryFile === ""
    ) {
      return {
        ok: false,
        code: "E_ABI_MANIFEST_INVALID",
        message: "ABI manifest is missing required top-level fields",
      };
    }
    return { ok: true, manifest: parsed };
  } catch (e) {
    return {
      ok: false,
      code: "E_ABI_MANIFEST_INVALID",
      message: `invalid ABI manifest JSON: ${(e as { message: string }).message}`,
    };
  }
}

function isValidAbiTypeDesc(
  typeDesc: string,
  definedStructs: Ref<Set<string>>,
  allowVoid: boolean,
  allowNullable: boolean,
): boolean {
  if (allowVoid && typeDesc === "void") return true;
  if (typeDesc === "string" || isScalar(typeDesc)) return true;
  if (typeDesc.startsWith("struct:")) {
    return definedStructs.has(typeDesc.slice(7));
  }
  if (allowNullable && typeDesc.startsWith("nullable:")) {
    return isValidAbiTypeDesc(
      typeDesc.slice(9),
      definedStructs,
      false,
      false,
    );
  }
  return false;
}

// Strictly validates all identifiers, filenames, type descriptors, and hex digests in a manifest.
function validateAbiManifestFields(manifest: Ref<AbiManifest>): string | undefined {
  if (!isSafePackageName(manifest.packageName)) {
    return `invalid packageName '${manifest.packageName}' in ABI manifest`;
  }
  if (!isSafePackageVersion(manifest.packageVersion)) {
    return `invalid packageVersion '${manifest.packageVersion}' in ABI manifest`;
  }
  if (!isSafeLibraryFilename(manifest.libraryFile)) {
    return `invalid libraryFile '${manifest.libraryFile}' in ABI manifest (must be a bare filename)`;
  }
  if (manifest.linkKind !== "static" && manifest.linkKind !== "shared") {
    return `invalid linkKind '${manifest.linkKind}' in ABI manifest (must be 'static' or 'shared')`;
  }
  if (!isSafeAsciiIdent(manifest.versionSymbol)) {
    return `invalid versionSymbol '${manifest.versionSymbol}' in ABI manifest`;
  }
  if (!isSafeAsciiIdent(manifest.fingerprintSymbol)) {
    return `invalid fingerprintSymbol '${manifest.fingerprintSymbol}' in ABI manifest`;
  }
  if (!isSafeAsciiIdent(manifest.freeSymbol)) {
    return `invalid freeSymbol '${manifest.freeSymbol}' in ABI manifest`;
  }
  if (!isSafeFingerprintHex(manifest.interfaceFingerprint)) {
    return `invalid interfaceFingerprint '${manifest.interfaceFingerprint}' in ABI manifest`;
  }
  if (!isSafeHex64(manifest.checksums.interface)) {
    return `invalid interface checksum digest in ABI manifest`;
  }
  if (!isSafeHex64(manifest.checksums.library)) {
    return `invalid library checksum digest in ABI manifest`;
  }

  let definedStructs = new Set<string>();
  for (const st of manifest.types) {
    if (!isSafeAsciiIdent(st.name)) {
      return `invalid struct name '${st.name}' in ABI manifest`;
    }
    if (definedStructs.has(st.name)) {
      return `duplicate struct name '${st.name}' in ABI manifest`;
    }
    let seenFields = new Set<string>();
    for (const f of st.fields) {
      if (!isSafeAsciiIdent(f.name)) {
        return `invalid field name '${f.name}' in struct '${st.name}'`;
      }
      if (seenFields.has(f.name)) {
        return `duplicate field name '${f.name}' in struct '${st.name}'`;
      }
      seenFields.add(f.name);
      if (!isValidAbiTypeDesc(f.type, definedStructs, false, false)) {
        return `invalid field type '${f.type}' for '${st.name}.${f.name}'`;
      }
    }
    definedStructs.add(st.name);
  }

  let seenFns = new Set<string>();
  for (const fn of manifest.functions) {
    if (!isSafeAsciiIdent(fn.name)) {
      return `invalid function name '${fn.name}' in ABI manifest`;
    }
    if (seenFns.has(fn.name)) {
      return `duplicate function name '${fn.name}' in ABI manifest`;
    }
    seenFns.add(fn.name);
    if (!isSafeAsciiIdent(fn.symbol)) {
      return `invalid symbol name '${fn.symbol}' for function '${fn.name}'`;
    }
    if (!isValidAbiTypeDesc(fn.returns, definedStructs, true, true)) {
      return `invalid return type '${fn.returns}' for function '${fn.name}'`;
    }
    if (fn.throws && fn.errorType !== "" && !isSafeAsciiIdent(fn.errorType)) {
      return `invalid errorType '${fn.errorType}' for function '${fn.name}'`;
    }
    let seenParams = new Set<string>();
    for (const p of fn.params) {
      if (!isSafeAsciiIdent(p.name)) {
        return `invalid parameter name '${p.name}' in function '${fn.name}'`;
      }
      if (seenParams.has(p.name)) {
        return `duplicate parameter name '${p.name}' in function '${fn.name}'`;
      }
      seenParams.add(p.name);
      if (!isValidAbiTypeDesc(p.type, definedStructs, false, true)) {
        return `invalid parameter type '${p.type}' for '${fn.name}(${p.name})'`;
      }
    }
  }
  return undefined;
}

// Validates a prebuilt package manifest and its compiled artifact against target, ABI version,
// identifiers, struct layouts, mangled symbols, interface/signature hashes, SHA-256 checksum,
// and optional expected function signatures.
export function validateAbiPackage(
  manifestPath: string,
  expectedTarget?: string,
  expectedFunctions?: AbiFunctionSpec[],
): AbiValidationResult {
  if (!existsSync(manifestPath)) {
    return {
      ok: false,
      code: "E_ABI_MANIFEST_INVALID",
      message: `ABI manifest not found: ${manifestPath}`,
    };
  }
  let raw: string;
  try {
    raw = readFileSync(manifestPath, "utf8");
  } catch (e) {
    return {
      ok: false,
      code: "E_ABI_MANIFEST_INVALID",
      message: `cannot read ABI manifest '${manifestPath}': ${(e as { message: string }).message}`,
    };
  }
  const parsedRes = parseAbiManifest(raw);
  if (parsedRes.ok === false) return parsedRes;
  const manifest = parsedRes.manifest;

  if (manifest.format !== ABI_FORMAT || manifest.abiVersion !== ABI_VERSION) {
    return {
      ok: false,
      code: "E_ABI_VERSION_MISMATCH",
      message: `ABI version mismatch in '${manifestPath}': expected ${ABI_FORMAT} (abiVersion ${ABI_VERSION}), found ${manifest.format} (abiVersion ${manifest.abiVersion})`,
    };
  }

  const fieldProblem = validateAbiManifestFields(manifest);
  if (fieldProblem !== undefined) {
    return {
      ok: false,
      code: "E_ABI_MANIFEST_INVALID",
      message: `${fieldProblem} in '${manifestPath}'`,
    };
  }

  const wantedTarget =
    expectedTarget !== undefined && expectedTarget !== ""
      ? expectedTarget!
      : (hostTriple() ?? `${process.arch}-${process.platform}`);
  if (manifest.target !== wantedTarget) {
    return {
      ok: false,
      code: "E_ABI_TARGET_MISMATCH",
      message: `target mismatch for prebuilt package '${manifest.packageName}': expected '${wantedTarget}', manifest was built for '${manifest.target}'`,
    };
  }

  if (manifest.checksums.algorithm !== "sha256") {
    return {
      ok: false,
      code: "E_ABI_CHECKSUM_MISMATCH",
      message: `unsupported checksum algorithm '${manifest.checksums.algorithm}' in '${manifestPath}'; expected 'sha256'`,
    };
  }

  // Verify expected mangled metadata and function symbols.
  const expectedVerSym = mangleVersionSymbol(manifest.packageName);
  const expectedFpSym = mangleFingerprintSymbol(manifest.packageName);
  const expectedFreeSym = mangleFreeSymbol(manifest.packageName);
  if (
    manifest.versionSymbol !== expectedVerSym ||
    manifest.fingerprintSymbol !== expectedFpSym ||
    manifest.freeSymbol !== expectedFreeSym
  ) {
    return {
      ok: false,
      code: "E_ABI_INTERFACE_MISMATCH",
      message: `metadata symbol mismatch in '${manifestPath}': manifest symbols do not match canonical mangling for '${manifest.packageName}'`,
    };
  }
  for (const fn of manifest.functions) {
    const expectedSym = mangleAbiSymbol(manifest.packageName, fn.name);
    if (fn.symbol !== expectedSym) {
      return {
        ok: false,
        code: "E_ABI_INTERFACE_MISMATCH",
        message: `symbol mismatch for function '${fn.name}' in '${manifestPath}': expected '${expectedSym}', found '${fn.symbol}'`,
      };
    }
  }

  // Recompute canonical C/ABI struct layouts and verify every size, align, and field offset.
  const ptrSize = pointerWidthForTriple(manifest.target);
  let verifiedStructs = new Map<string, AbiStructLayout>();
  for (const st of manifest.types) {
    let rawFields: { name: string; type: string }[] = [];
    for (const f of st.fields) {
      rawFields.push({ name: f.name.clone(), type: f.type.clone() });
    }
    const recomputed = computeStructLayout(
      st.name,
      rawFields,
      verifiedStructs,
      st.frozen,
      ptrSize,
    );
    if (st.size !== recomputed.size || st.align !== recomputed.align) {
      return {
        ok: false,
        code: "E_ABI_INTERFACE_MISMATCH",
        message: `struct layout mismatch for '${st.name}' in '${manifestPath}': expected size=${recomputed.size} align=${recomputed.align}, found size=${st.size} align=${st.align}`,
      };
    }
    for (let i: usize = 0; i < st.fields.length; i++) {
      const got: Ref<AbiFieldLayout> = st.fields[i]!;
      const exp: Ref<AbiFieldLayout> = recomputed.fields[i]!;
      if (
        got.offset !== exp.offset ||
        got.size !== exp.size ||
        got.align !== exp.align
      ) {
        return {
          ok: false,
          code: "E_ABI_INTERFACE_MISMATCH",
          message: `field layout mismatch for '${st.name}.${got.name}' in '${manifestPath}': expected offset=${exp.offset} size=${exp.size} align=${exp.align}, found offset=${got.offset} size=${got.size} align=${got.align}`,
        };
      }
    }
    verifiedStructs.set(st.name, recomputed);
  }

  // Recompute canonical interface digest and verify every function signatureHash.
  const canonical = canonicalInterfaceString(
    manifest.abiVersion,
    manifest.target,
    manifest.packageName,
    manifest.linkKind,
    manifest.versionSymbol,
    manifest.fingerprintSymbol,
    manifest.freeSymbol,
    manifest.types,
    manifest.functions,
  );
  const expectedIfaceHash = sha256Text(canonical);
  const expectedFingerprint = fingerprintFromHex(expectedIfaceHash);
  if (
    manifest.checksums.interface !== expectedIfaceHash ||
    manifest.interfaceFingerprint !== expectedFingerprint
  ) {
    return {
      ok: false,
      code: "E_ABI_INTERFACE_MISMATCH",
      message: `interface integrity mismatch in '${manifestPath}': manifest signatures or layouts do not match recorded interface digest`,
    };
  }

  for (const fn of manifest.functions) {
    const recomputed = computeSignatureHash(fn, manifest.types);
    if (fn.signatureHash !== recomputed) {
      return {
        ok: false,
        code: "E_ABI_INTERFACE_MISMATCH",
        message: `signature hash mismatch for exported function '${fn.name}' in '${manifestPath}': expected ${recomputed}, found ${fn.signatureHash}`,
      };
    }
  }

  // Check library file existence and SHA-256 digest.
  const libraryPath = join(dirname(manifestPath), manifest.libraryFile);
  if (!existsSync(libraryPath)) {
    return {
      ok: false,
      code: "E_ABI_LIBRARY_MISSING",
      message: `prebuilt library file '${manifest.libraryFile}' not found beside '${manifestPath}'`,
    };
  }
  let actualSha: string;
  try {
    actualSha = sha256File(libraryPath);
  } catch (e) {
    return {
      ok: false,
      code: "E_ABI_CHECKSUM_MISMATCH",
      message: `cannot read prebuilt library '${libraryPath}': ${(e as { message: string }).message}`,
    };
  }
  if (actualSha !== manifest.checksums.library) {
    return {
      ok: false,
      code: "E_ABI_CHECKSUM_MISMATCH",
      message: `SHA-256 checksum mismatch for '${libraryPath}': expected ${manifest.checksums.library}, got ${actualSha} (artifact may be corrupted or tampered)`,
    };
  }

  // Optional strict validation against consumer-expected function signatures.
  if (expectedFunctions !== undefined) {
    for (const exp of expectedFunctions!) {
      let matched: AbiFunctionSpec | undefined = undefined;
      for (const fn of manifest.functions) {
        if (fn.name === exp.name) {
          matched = fn.clone();
          break;
        }
      }
      if (matched === undefined) {
        return {
          ok: false,
          code: "E_ABI_SYMBOL_MISMATCH",
          message: `missing exported symbol '${exp.name}' in prebuilt package '${manifest.packageName}'`,
        };
      }
      const m = matched!;
      if (
        m.returns !== exp.returns ||
        m.throws !== exp.throws ||
        m.params.length !== exp.params.length
      ) {
        return {
          ok: false,
          code: "E_ABI_SYMBOL_MISMATCH",
          message: `signature mismatch for '${exp.name}' in prebuilt package '${manifest.packageName}': expected (${exp.params.map((p) => p.type).join(", ")}) -> ${exp.returns}${exp.throws ? " throws" : ""}, found (${m.params.map((p) => p.type).join(", ")}) -> ${m.returns}${m.throws ? " throws" : ""}`,
        };
      }
      for (let i: usize = 0; i < exp.params.length; i++) {
        if (m.params[i]!.type !== exp.params[i]!.type) {
          return {
            ok: false,
            code: "E_ABI_SYMBOL_MISMATCH",
            message: `parameter ${i} type mismatch for '${exp.name}' in prebuilt package '${manifest.packageName}': expected '${exp.params[i]!.type}', found '${m.params[i]!.type}'`,
          };
        }
      }
      if (exp.signatureHash !== "" && m.signatureHash !== exp.signatureHash) {
        return {
          ok: false,
          code: "E_ABI_SYMBOL_MISMATCH",
          message: `signature hash mismatch for '${exp.name}' in prebuilt package '${manifest.packageName}': expected ${exp.signatureHash}, found ${m.signatureHash}`,
        };
      }
    }
  }

  return { ok: true, manifest, libraryPath };
}

// --- Code generation helpers for library-side ABI shim and consumer-side Fish bindings ---

function abiStructTypeName(name: string): string {
  return `__Abi_${name}`;
}

function cFieldType(typeDesc: string): string {
  if (typeDesc === "string") return "__AbiStr";
  if (typeDesc.startsWith("struct:"))
    return abiStructTypeName(typeDesc.slice(7));
  return typeDesc;
}

function defaultValForType(typeDesc: string): string {
  if (typeDesc === "boolean") return "false";
  if (typeDesc === "f32") return "0.0 as f32";
  if (typeDesc === "f64") return "0.0";
  if (isScalar(typeDesc)) return `0 as ${typeDesc}`;
  if (typeDesc === "string") return "new __AbiStr()";
  if (typeDesc.startsWith("struct:"))
    return `new ${abiStructTypeName(typeDesc.slice(7))}()`;
  return "0";
}

function fishTypeOf(typeDesc: string): string {
  if (typeDesc.startsWith("nullable:")) {
    return `${fishTypeOf(typeDesc.slice(9))} | null`;
  }
  if (typeDesc.startsWith("struct:")) return typeDesc.slice(7);
  return typeDesc;
}

function emitAbiStructClasses(types: Ref<AbiStructLayout[]>): string[] {
  let lines: string[] = [
    "@c",
    "class __AbiStr {",
    "  ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };",
    "  len: usize = 0;",
    "}",
    "",
  ];
  for (const st of types) {
    lines.push("@c");
    lines.push(`class ${abiStructTypeName(st.name)} {`);
    if (st.fields.length === 0) {
      // Explicit 1-byte padding so LLVM layout matches computeStructLayout's 1-byte empty size.
      lines.push("  _pad: u8 = 0 as u8;");
    } else {
      for (const f of st.fields) {
        lines.push(
          `  ${f.name}: ${cFieldType(f.type)} = ${defaultValForType(f.type)};`,
        );
      }
    }
    lines.push("}");
    lines.push("");
  }
  return lines;
}

function abiParamListForFn(fn: Ref<AbiFunctionSpec>): string[] {
  let params: string[] = [];
  for (let i: usize = 0; i < fn.params.length; i++) {
    const p: Ref<AbiParamSpec> = fn.params[i]!;
    if (p.type === "string") {
      params.push(`__fsh_abi_p${i}_ptr: Ptr<u8>`);
      params.push(`__fsh_abi_p${i}_len: usize`);
    } else if (p.type.startsWith("struct:")) {
      params.push(
        `__fsh_abi_p${i}_ptr: Ptr<${abiStructTypeName(p.type.slice(7))}>`,
      );
    } else if (p.type.startsWith("nullable:")) {
      const inner = p.type.slice(9);
      params.push(`__fsh_abi_p${i}_present: u8`);
      if (inner === "string") {
        params.push(`__fsh_abi_p${i}_ptr: Ptr<u8>`);
        params.push(`__fsh_abi_p${i}_len: usize`);
      } else if (inner.startsWith("struct:")) {
        params.push(
          `__fsh_abi_p${i}_ptr: Ptr<${abiStructTypeName(inner.slice(7))}>`,
        );
      } else {
        params.push(`__fsh_abi_p${i}_val: ${inner}`);
      }
    } else {
      params.push(`__fsh_abi_p${i}: ${p.type}`);
    }
  }
  const ret = fn.returns;
  if (ret.startsWith("nullable:")) {
    const inner = ret.slice(9);
    params.push("__fsh_abi_out_present: MutPtr<u8>");
    if (inner === "string") {
      params.push("__fsh_abi_out_ptr: MutPtr<MutPtr<u8>>");
      params.push("__fsh_abi_out_len: MutPtr<usize>");
    } else if (inner.startsWith("struct:")) {
      params.push(
        `__fsh_abi_out: MutPtr<${abiStructTypeName(inner.slice(7))}>`,
      );
    } else {
      params.push(`__fsh_abi_out: MutPtr<${inner}>`);
    }
  } else if (ret === "string") {
    params.push("__fsh_abi_out_ptr: MutPtr<MutPtr<u8>>");
    params.push("__fsh_abi_out_len: MutPtr<usize>");
  } else if (ret.startsWith("struct:")) {
    params.push(`__fsh_abi_out: MutPtr<${abiStructTypeName(ret.slice(7))}>`);
  } else if (fn.throws && ret !== "void") {
    params.push(`__fsh_abi_out: MutPtr<${ret}>`);
  }
  if (fn.throws) {
    params.push("__fsh_abi_err_ptr: MutPtr<MutPtr<u8>>");
    params.push("__fsh_abi_err_len: MutPtr<usize>");
  }
  return params;
}

function abiReturnTypeForFn(fn: Ref<AbiFunctionSpec>): string {
  if (fn.throws) return "u8";
  const ret = fn.returns;
  if (
    ret === "void" ||
    ret === "string" ||
    ret.startsWith("struct:") ||
    ret.startsWith("nullable:")
  ) {
    return "void";
  }
  return ret;
}

// Generates the pure-Fish library-side ABI wrapper module that compiles into the prebuilt object.
export function generateLibraryShim(
  sourceFile: string,
  shimDir: string,
  manifest: Ref<AbiManifest>,
  origins: Ref<AbiStructOrigin[]>,
): string {
  let relImport = relative(shimDir, sourceFile).replaceAll("\\", "/");
  if (!relImport.startsWith(".")) relImport = `./${relImport}`;

  let originByName = new Map<string, AbiStructOrigin>();
  for (const o of origins) originByName.set(o.name, o.clone());
  let structSizeByName = new Map<string, usize>();
  for (const st of manifest.types) structSizeByName.set(st.name, st.size);

  let importNames: string[] = [];
  for (const fn of manifest.functions) importNames.push(fn.name.clone());
  for (const o of origins) {
    if (!importNames.includes(o.name)) importNames.push(o.name.clone());
  }

  let lines: string[] = [
    "// Generated stable ABI v1 library shim.",
    `import { ${importNames.join(", ")} } from ${JSON.stringify(relImport)};`,
    "",
    'declare function malloc(size: usize): MutPtr<u8>;',
    'declare function free(p: MutPtr<u8>): void;',
    'declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;',
    "",
    ...emitAbiStructClasses(manifest.types),
    "function _abi_read_str(ptr: Ptr<u8>, len: usize): string {",
    '  if (len === (0 as usize)) return "";',
    '  if (unsafe { ptr as usize } === (0 as usize)) panic("stable ABI null pointer with non-zero length");',
    '  if (len > (0x3fffffff as usize)) panic("stable ABI string length exceeds limit");',
    "  let bytes: u8[] = new Array(len as i64).fill(0 as u8);",
    '  if (bytes.length !== len) panic("stable ABI buffer allocation mismatch");',
    "  unsafe { memcpy(mutPtrOf(bytes[0]), ptr, len); }",
    "  return new TextDecoder().decode(bytes);",
    "}",
    "",
    "function _abi_alloc_str(s: Ref<string>): __AbiStr {",
    "  const encoded = new TextEncoder().encode(s);",
    "  const n: usize = encoded.length;",
    "  let out = new __AbiStr();",
    "  out.len = n;",
    "  if (n === (0 as usize)) {",
    "    out.ptr = unsafe { nullPtr<u8>() };",
    "    return out;",
    "  }",
    "  const buf = unsafe { malloc(n) };",
    '  if (unsafe { buf as usize } === (0 as usize)) panic("stable ABI allocation failed");',
    "  unsafe { memcpy(buf, ptrOf(encoded[0]), n); }",
    "  out.ptr = buf;",
    "  return out;",
    "}",
    "",
    "function _abi_write_str(s: Ref<string>, outPtr: MutPtr<MutPtr<u8>>, outLen: MutPtr<usize>): void {",
    "  const packed = _abi_alloc_str(s);",
    "  unsafe {",
    "    outPtr.write(packed.ptr);",
    "    outLen.write(packed.len);",
    "  }",
    "}",
    "",
  ];

  // Emit pack/unpack helpers for each struct type.
  for (const st of manifest.types) {
    const abiName = abiStructTypeName(st.name);
    const origin = originByName.get(st.name);
    const isClass = origin !== undefined && origin!.isClass;

    lines.push(
      `function _abi_pack_${st.name}(v: Ref<${st.name}>): ${abiName} {`,
    );
    lines.push(`  let out = new ${abiName}();`);
    for (const f of st.fields) {
      if (f.type === "string") {
        lines.push(`  out.${f.name} = _abi_alloc_str(v.${f.name});`);
      } else if (f.type.startsWith("struct:")) {
        lines.push(
          `  out.${f.name} = _abi_pack_${f.type.slice(7)}(v.${f.name});`,
        );
      } else {
        lines.push(`  out.${f.name} = v.${f.name};`);
      }
    }
    lines.push("  return out;");
    lines.push("}");
    lines.push("");

    lines.push(
      `function _abi_unpack_${st.name}(v: Ref<${abiName}>): ${st.name} {`,
    );
    if (isClass) {
      lines.push(`  let out = new ${st.name}();`);
      for (const f of st.fields) {
        if (f.type === "string") {
          lines.push(
            `  out.${f.name} = _abi_read_str(unsafe { v.${f.name}.ptr as Ptr<u8> }, v.${f.name}.len);`,
          );
        } else if (f.type.startsWith("struct:")) {
          lines.push(
            `  out.${f.name} = _abi_unpack_${f.type.slice(7)}(v.${f.name});`,
          );
        } else {
          lines.push(`  out.${f.name} = v.${f.name};`);
        }
      }
      lines.push("  return out;");
    } else {
      let fieldInits: string[] = [];
      for (const f of st.fields) {
        if (f.type === "string") {
          fieldInits.push(
            `${f.name}: _abi_read_str(unsafe { v.${f.name}.ptr as Ptr<u8> }, v.${f.name}.len)`,
          );
        } else if (f.type.startsWith("struct:")) {
          fieldInits.push(
            `${f.name}: _abi_unpack_${f.type.slice(7)}(v.${f.name})`,
          );
        } else {
          fieldInits.push(`${f.name}: v.${f.name}`);
        }
      }
      lines.push(`  return { ${fieldInits.join(", ")} };`);
    }
    lines.push("}");
    lines.push("");
  }

  // Export ABI metadata symbols.
  lines.push(`export function ${manifest.versionSymbol}(): u32 {`);
  lines.push(`  return ${manifest.abiVersion} as u32;`);
  lines.push("}");
  lines.push("");
  lines.push(`export function ${manifest.fingerprintSymbol}(): u64 {`);
  lines.push(`  return 0x${manifest.interfaceFingerprint} as u64;`);
  lines.push("}");
  lines.push("");
  lines.push(`export function ${manifest.freeSymbol}(ptr: MutPtr<u8>): void {`);
  lines.push("  if (unsafe { ptr as usize } !== (0 as usize)) unsafe { free(ptr); }");
  lines.push("}");
  lines.push("");

  // Export each wrapped function.
  for (const fn of manifest.functions) {
    const abiParams = abiParamListForFn(fn);
    const abiRet = abiReturnTypeForFn(fn);
    lines.push(
      `export function ${fn.symbol}(${abiParams.join(", ")}): ${abiRet} {`,
    );
    const indent = fn.throws ? "    " : "  ";
    if (fn.throws) lines.push("  try {");

    let callArgs: string[] = [];
    for (let i: usize = 0; i < fn.params.length; i++) {
      const p: Ref<AbiParamSpec> = fn.params[i]!;
      if (p.type === "string") {
        lines.push(
          `${indent}const __fsh_abi_a${i} = _abi_read_str(__fsh_abi_p${i}_ptr, __fsh_abi_p${i}_len);`,
        );
        callArgs.push(`__fsh_abi_a${i}`);
      } else if (p.type.startsWith("struct:")) {
        const sName = p.type.slice(7);
        const sSize = structSizeByName.get(sName) ?? (1 as usize);
        lines.push(
          `${indent}let __fsh_abi_raw${i} = new ${abiStructTypeName(sName)}();`,
        );
        lines.push(
          `${indent}unsafe { memcpy(mutPtrOf(__fsh_abi_raw${i}) as MutPtr<u8>, __fsh_abi_p${i}_ptr as Ptr<u8>, ${sSize} as usize); }`,
        );
        lines.push(
          `${indent}const __fsh_abi_a${i} = _abi_unpack_${sName}(__fsh_abi_raw${i});`,
        );
        callArgs.push(`__fsh_abi_a${i}`);
      } else if (p.type.startsWith("nullable:")) {
        const inner = p.type.slice(9);
        const fType = fishTypeOf(p.type);
        lines.push(`${indent}let __fsh_abi_a${i}: ${fType} = null;`);
        lines.push(`${indent}if (__fsh_abi_p${i}_present !== (0 as u8)) {`);
        if (inner === "string") {
          lines.push(
            `${indent}  __fsh_abi_a${i} = _abi_read_str(__fsh_abi_p${i}_ptr, __fsh_abi_p${i}_len);`,
          );
        } else if (inner.startsWith("struct:")) {
          const sName = inner.slice(7);
          const sSize = structSizeByName.get(sName) ?? (1 as usize);
          lines.push(
            `${indent}  let __fsh_abi_raw${i} = new ${abiStructTypeName(sName)}();`,
          );
          lines.push(
            `${indent}  unsafe { memcpy(mutPtrOf(__fsh_abi_raw${i}) as MutPtr<u8>, __fsh_abi_p${i}_ptr as Ptr<u8>, ${sSize} as usize); }`,
          );
          lines.push(
            `${indent}  __fsh_abi_a${i} = _abi_unpack_${sName}(__fsh_abi_raw${i});`,
          );
        } else {
          lines.push(`${indent}  __fsh_abi_a${i} = __fsh_abi_p${i}_val;`);
        }
        lines.push(`${indent}}`);
        callArgs.push(`__fsh_abi_a${i}`);
      } else {
        callArgs.push(`__fsh_abi_p${i}`);
      }
    }

    const callExpr = `${fn.name}(${callArgs.join(", ")})`;
    const ret = fn.returns;
    if (ret === "void") {
      lines.push(`${indent}${callExpr};`);
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push(`${indent}const __fsh_abi_res = ${callExpr};`);
      lines.push(`${indent}if (__fsh_abi_res === null) {`);
      lines.push(`${indent}  unsafe { __fsh_abi_out_present.write(0 as u8); }`);
      lines.push(`${indent}} else {`);
      lines.push(`${indent}  unsafe { __fsh_abi_out_present.write(1 as u8); }`);
      if (inner === "string") {
        lines.push(
          `${indent}  _abi_write_str(__fsh_abi_res, __fsh_abi_out_ptr, __fsh_abi_out_len);`,
        );
      } else if (inner.startsWith("struct:")) {
        const sName = inner.slice(7);
        const sSize = structSizeByName.get(sName) ?? (1 as usize);
        lines.push(
          `${indent}  const __fsh_abi_packed = _abi_pack_${sName}(__fsh_abi_res);`,
        );
        lines.push(
          `${indent}  unsafe { memcpy(__fsh_abi_out as MutPtr<u8>, ptrOf(__fsh_abi_packed) as Ptr<u8>, ${sSize} as usize); }`,
        );
      } else {
        lines.push(`${indent}  unsafe { __fsh_abi_out.write(__fsh_abi_res); }`);
      }
      lines.push(`${indent}}`);
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret === "string") {
      lines.push(`${indent}const __fsh_abi_res = ${callExpr};`);
      lines.push(
        `${indent}_abi_write_str(__fsh_abi_res, __fsh_abi_out_ptr, __fsh_abi_out_len);`,
      );
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret.startsWith("struct:")) {
      const sName = ret.slice(7);
      const sSize = structSizeByName.get(sName) ?? (1 as usize);
      lines.push(`${indent}const __fsh_abi_res = ${callExpr};`);
      lines.push(
        `${indent}const __fsh_abi_packed = _abi_pack_${sName}(__fsh_abi_res);`,
      );
      lines.push(
        `${indent}unsafe { memcpy(__fsh_abi_out as MutPtr<u8>, ptrOf(__fsh_abi_packed) as Ptr<u8>, ${sSize} as usize); }`,
      );
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (fn.throws) {
      lines.push(`${indent}const __fsh_abi_res = ${callExpr};`);
      lines.push(`${indent}unsafe { __fsh_abi_out.write(__fsh_abi_res); }`);
      lines.push(`${indent}return 0 as u8;`);
    } else {
      lines.push(`${indent}return ${callExpr};`);
    }

    if (fn.throws) {
      lines.push("  } catch (__fsh_abi_e) {");
      lines.push(
        "    _abi_write_str(__fsh_abi_e.message, __fsh_abi_err_ptr, __fsh_abi_err_len);",
      );
      lines.push("    return 1 as u8;");
      lines.push("  }");
    }
    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}

// Generates the pure-Fish consumer binding module imported by downstream Fish programs.
/** @throws {Error} */
export function generateConsumerBinding(manifest: Ref<AbiManifest>): string {
  const fieldProblem = validateAbiManifestFields(manifest);
  if (fieldProblem !== undefined) {
    throw new Error(`E_ABI_MANIFEST_INVALID: ${fieldProblem}`);
  }
  const safePkgJson = JSON.stringify(manifest.packageName);
  const safeVerJson = JSON.stringify(manifest.packageVersion);

  let lines: string[] = [
    `// Generated stable ABI v1 consumer bindings for package ${safePkgJson} (${safeVerJson}).`,
    "",
    'declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;',
    `declare function ${manifest.versionSymbol}(): u32;`,
    `declare function ${manifest.fingerprintSymbol}(): u64;`,
    `declare function ${manifest.freeSymbol}(ptr: MutPtr<u8>): void;`,
    "",
  ];

  // Exported Fish record types for each ABI struct.
  for (const st of manifest.types) {
    lines.push(`export type ${st.name} = {`);
    for (const f of st.fields) {
      lines.push(`  ${f.name}: ${fishTypeOf(f.type)};`);
    }
    lines.push("};");
    lines.push("");
  }

  // Internal C ABI layout classes.
  for (const l of emitAbiStructClasses(manifest.types)) lines.push(l);

  // Extern declarations for all exported ABI symbols.
  for (const fn of manifest.functions) {
    const abiParams = abiParamListForFn(fn);
    const abiRet = abiReturnTypeForFn(fn);
    lines.push(
      `declare function ${fn.symbol}(${abiParams.join(", ")}): ${abiRet};`,
    );
  }
  lines.push("");

  // Non-freeing string decode helper (with bounds and null-pointer checks).
  lines.push(
    "function _abi_peek_str(__fsh_abi_ptr: MutPtr<u8>, __fsh_abi_len: usize): string {",
  );
  lines.push('  if (__fsh_abi_len === (0 as usize)) return "";');
  lines.push(
    '  if (unsafe { __fsh_abi_ptr as usize } === (0 as usize)) panic("stable ABI null pointer with non-zero length");',
  );
  lines.push(
    '  if (__fsh_abi_len > (0x3fffffff as usize)) panic("stable ABI string length exceeds limit");',
  );
  lines.push(
    "  let __fsh_abi_bytes: u8[] = new Array(__fsh_abi_len as i64).fill(0 as u8);",
  );
  lines.push(
    '  if (__fsh_abi_bytes.length !== __fsh_abi_len) panic("stable ABI buffer allocation mismatch");',
  );
  lines.push(
    "  unsafe { memcpy(mutPtrOf(__fsh_abi_bytes[0]), __fsh_abi_ptr as Ptr<u8>, __fsh_abi_len); }",
  );
  lines.push("  return new TextDecoder().decode(__fsh_abi_bytes);");
  lines.push("}");
  lines.push("");

  // Owning string decode helper (always frees buffer in finally).
  lines.push(
    "function _abi_take_str(__fsh_abi_ptr: MutPtr<u8>, __fsh_abi_len: usize): string {",
  );
  lines.push("  try {");
  lines.push("    return _abi_peek_str(__fsh_abi_ptr, __fsh_abi_len);");
  lines.push("  } finally {");
  lines.push(
    `    if (unsafe { __fsh_abi_ptr as usize } !== (0 as usize)) unsafe { ${manifest.freeSymbol}(__fsh_abi_ptr); }`,
  );
  lines.push("  }");
  lines.push("}");
  lines.push("");

  // Struct pack/unpack/free helpers on consumer side.
  for (const st of manifest.types) {
    const abiName = abiStructTypeName(st.name);

    // Recursively free every string buffer inside an ABI struct.
    lines.push(
      `function _abi_free_fields_${st.name}(__fsh_abi_raw: Ref<${abiName}>): void {`,
    );
    for (const f of st.fields) {
      if (f.type === "string") {
        lines.push(
          `  if (unsafe { __fsh_abi_raw.${f.name}.ptr as usize } !== (0 as usize)) unsafe { ${manifest.freeSymbol}(__fsh_abi_raw.${f.name}.ptr); }`,
        );
      } else if (f.type.startsWith("struct:")) {
        lines.push(
          `  _abi_free_fields_${f.type.slice(7)}(__fsh_abi_raw.${f.name});`,
        );
      }
    }
    lines.push("}");
    lines.push("");

    // Decode struct fields without freeing (used inside try/finally).
    lines.push(
      `function _abi_peek_${st.name}(__fsh_abi_raw: Ref<${abiName}>): ${st.name} {`,
    );
    let inits: string[] = [];
    for (const f of st.fields) {
      if (f.type === "string") {
        inits.push(
          `${f.name}: _abi_peek_str(__fsh_abi_raw.${f.name}.ptr, __fsh_abi_raw.${f.name}.len)`,
        );
      } else if (f.type.startsWith("struct:")) {
        inits.push(
          `${f.name}: _abi_peek_${f.type.slice(7)}(__fsh_abi_raw.${f.name})`,
        );
      } else {
        inits.push(`${f.name}: __fsh_abi_raw.${f.name}`);
      }
    }
    lines.push(`  return { ${inits.join(", ")} };`);
    lines.push("}");
    lines.push("");

    // Take ownership of returned ABI struct, guaranteeing all string buffers are freed even if decoding throws.
    lines.push(
      `function _abi_take_${st.name}(__fsh_abi_raw: Ref<${abiName}>): ${st.name} {`,
    );
    lines.push("  try {");
    lines.push(`    return _abi_peek_${st.name}(__fsh_abi_raw);`);
    lines.push("  } finally {");
    lines.push(`    _abi_free_fields_${st.name}(__fsh_abi_raw);`);
    lines.push("  }");
    lines.push("}");
    lines.push("");

    // Pack consumer struct into ABI struct for passing as Ptr<__Abi_Struct>.
    lines.push(
      `function _abi_put_${st.name}(__fsh_abi_v: Ref<${st.name}>, __fsh_abi_pin: Mut<u8[][]>): ${abiName} {`,
    );
    lines.push(`  let __fsh_abi_out = new ${abiName}();`);
    for (const f of st.fields) {
      if (f.type === "string") {
        lines.push(
          `  const __fsh_abi_enc_${f.name} = new TextEncoder().encode(__fsh_abi_v.${f.name});`,
        );
        lines.push(
          `  const __fsh_abi_len_${f.name}: usize = __fsh_abi_enc_${f.name}.length;`,
        );
        lines.push(`  __fsh_abi_pin.push(__fsh_abi_enc_${f.name});`);
        lines.push(
          `  const __fsh_abi_idx_${f.name}: usize = __fsh_abi_pin.length - 1;`,
        );
        lines.push(`  let __fsh_abi_s_${f.name} = new __AbiStr();`);
        lines.push(`  __fsh_abi_s_${f.name}.len = __fsh_abi_len_${f.name};`);
        lines.push(
          `  __fsh_abi_s_${f.name}.ptr = __fsh_abi_len_${f.name} === (0 as usize) ? unsafe { nullPtr<u8>() } : unsafe { ptrOf(__fsh_abi_pin[__fsh_abi_idx_${f.name}]![0]) as MutPtr<u8> };`,
        );
        lines.push(`  __fsh_abi_out.${f.name} = __fsh_abi_s_${f.name};`);
      } else if (f.type.startsWith("struct:")) {
        lines.push(
          `  __fsh_abi_out.${f.name} = _abi_put_${f.type.slice(7)}(__fsh_abi_v.${f.name}, __fsh_abi_pin);`,
        );
      } else {
        lines.push(`  __fsh_abi_out.${f.name} = __fsh_abi_v.${f.name};`);
      }
    }
    lines.push("  return __fsh_abi_out;");
    lines.push("}");
    lines.push("");
  }

  // Runtime ABI version and fingerprint check.
  const verErrPrefix = JSON.stringify(
    `stable ABI version mismatch for '${manifest.packageName}': expected ${manifest.abiVersion}, linked binary reported `,
  );
  const fpErrMsg = JSON.stringify(
    `stable ABI interface fingerprint mismatch for '${manifest.packageName}'`,
  );
  lines.push("export function verifyAbiRuntime(): void throws Error {");
  lines.push(`  const __fsh_abi_ver = unsafe { ${manifest.versionSymbol}() };`);
  lines.push(`  if (__fsh_abi_ver !== (${manifest.abiVersion} as u32)) {`);
  lines.push(`    throw new Error(${verErrPrefix} + \`\${__fsh_abi_ver}\`);`);
  lines.push("  }");
  lines.push(
    `  const __fsh_abi_fp = unsafe { ${manifest.fingerprintSymbol}() };`,
  );
  lines.push(
    `  if (__fsh_abi_fp !== (0x${manifest.interfaceFingerprint} as u64)) {`,
  );
  lines.push(`    throw new Error(${fpErrMsg});`);
  lines.push("  }");
  lines.push("}");
  lines.push("");

  // Exported Fish wrapper functions.
  for (const fn of manifest.functions) {
    let fParams: string[] = [];
    for (const p of fn.params) {
      fParams.push(`${p.name}: ${fishTypeOf(p.type)}`);
    }
    const retFish = fishTypeOf(fn.returns);
    const throwsClause = fn.throws ? ` throws Error` : "";
    lines.push(
      `export function ${fn.name}(${fParams.join(", ")}): ${retFish}${throwsClause} {`,
    );

    let needsPin = false;
    for (const p of fn.params) {
      const inner = p.type.startsWith("nullable:") ? p.type.slice(9) : p.type;
      if (inner.startsWith("struct:")) needsPin = true;
    }
    if (needsPin) lines.push("  let __fsh_abi_pin: u8[][] = [];");

    let callArgs: string[] = [];
    for (let i: usize = 0; i < fn.params.length; i++) {
      const p: Ref<AbiParamSpec> = fn.params[i]!;
      if (p.type === "string") {
        lines.push(
          `  const __fsh_abi_b${i} = new TextEncoder().encode(${p.name});`,
        );
        callArgs.push(
          `__fsh_abi_b${i}.length === (0 as usize) ? unsafe { nullPtr<u8>() as Ptr<u8> } : ptrOf(__fsh_abi_b${i}[0])`,
        );
        callArgs.push(`__fsh_abi_b${i}.length`);
      } else if (p.type.startsWith("struct:")) {
        lines.push(
          `  const __fsh_abi_s${i} = _abi_put_${p.type.slice(7)}(${p.name}, __fsh_abi_pin);`,
        );
        callArgs.push(`ptrOf(__fsh_abi_s${i})`);
      } else if (p.type.startsWith("nullable:")) {
        const inner = p.type.slice(9);
        lines.push(
          `  const __fsh_abi_has${i}: u8 = ${p.name} === null ? (0 as u8) : (1 as u8);`,
        );
        callArgs.push(`__fsh_abi_has${i}`);
        if (inner === "string") {
          lines.push(
            `  const __fsh_abi_b${i}: u8[] = ${p.name} === null ? [] : new TextEncoder().encode(${p.name});`,
          );
          callArgs.push(
            `__fsh_abi_b${i}.length === (0 as usize) ? unsafe { nullPtr<u8>() as Ptr<u8> } : ptrOf(__fsh_abi_b${i}[0])`,
          );
          callArgs.push(`__fsh_abi_b${i}.length`);
        } else if (inner.startsWith("struct:")) {
          const abiName = abiStructTypeName(inner.slice(7));
          lines.push(
            `  const __fsh_abi_s${i} = ${p.name} === null ? new ${abiName}() : _abi_put_${inner.slice(7)}(${p.name}, __fsh_abi_pin);`,
          );
          callArgs.push(`ptrOf(__fsh_abi_s${i})`);
        } else {
          lines.push(
            `  const __fsh_abi_v${i}: ${inner} = ${p.name} === null ? (${defaultValForType(inner)}) : ${p.name};`,
          );
          callArgs.push(`__fsh_abi_v${i}`);
        }
      } else {
        callArgs.push(p.name.clone());
      }
    }

    const ret = fn.returns;
    if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push("  let __fsh_abi_out_present: u8 = 0 as u8;");
      callArgs.push("mutPtrOf(__fsh_abi_out_present)");
      if (inner === "string") {
        lines.push(
          "  let __fsh_abi_out_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };",
        );
        lines.push("  let __fsh_abi_out_len: usize = 0;");
        callArgs.push("mutPtrOf(__fsh_abi_out_ptr)");
        callArgs.push("mutPtrOf(__fsh_abi_out_len)");
      } else if (inner.startsWith("struct:")) {
        const abiName = abiStructTypeName(inner.slice(7));
        lines.push(`  let __fsh_abi_out = new ${abiName}();`);
        callArgs.push("mutPtrOf(__fsh_abi_out)");
      } else {
        lines.push(
          `  let __fsh_abi_out: ${inner} = ${defaultValForType(inner)};`,
        );
        callArgs.push("mutPtrOf(__fsh_abi_out)");
      }
    } else if (ret === "string") {
      lines.push(
        "  let __fsh_abi_out_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };",
      );
      lines.push("  let __fsh_abi_out_len: usize = 0;");
      callArgs.push("mutPtrOf(__fsh_abi_out_ptr)");
      callArgs.push("mutPtrOf(__fsh_abi_out_len)");
    } else if (ret.startsWith("struct:")) {
      const abiName = abiStructTypeName(ret.slice(7));
      lines.push(`  let __fsh_abi_out = new ${abiName}();`);
      callArgs.push("mutPtrOf(__fsh_abi_out)");
    } else if (fn.throws && ret !== "void") {
      lines.push(`  let __fsh_abi_out: ${ret} = ${defaultValForType(ret)};`);
      callArgs.push("mutPtrOf(__fsh_abi_out)");
    }

    if (fn.throws) {
      lines.push(
        "  let __fsh_abi_err_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };",
      );
      lines.push("  let __fsh_abi_err_len: usize = 0;");
      callArgs.push("mutPtrOf(__fsh_abi_err_ptr)");
      callArgs.push("mutPtrOf(__fsh_abi_err_len)");
      lines.push(
        `  const __fsh_abi_status = unsafe { ${fn.symbol}(${callArgs.join(", ")}) };`,
      );
      lines.push("  if (__fsh_abi_status !== (0 as u8)) {");
      lines.push(
        "    const __fsh_abi_msg = _abi_take_str(__fsh_abi_err_ptr, __fsh_abi_err_len);",
      );
      lines.push("    throw new Error(__fsh_abi_msg);");
      lines.push("  }");
    } else if (
      ret === "void" ||
      ret === "string" ||
      ret.startsWith("struct:") ||
      ret.startsWith("nullable:")
    ) {
      lines.push(`  unsafe { ${fn.symbol}(${callArgs.join(", ")}); }`);
    } else {
      lines.push(
        `  return unsafe { ${fn.symbol}(${callArgs.join(", ")}) };`,
      );
    }

    if (ret === "void") {
      // nothing to return
    } else if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push("  if (__fsh_abi_out_present === (0 as u8)) return null;");
      if (inner === "string") {
        lines.push(
          "  return _abi_take_str(__fsh_abi_out_ptr, __fsh_abi_out_len);",
        );
      } else if (inner.startsWith("struct:")) {
        lines.push(`  return _abi_take_${inner.slice(7)}(__fsh_abi_out);`);
      } else {
        lines.push("  return __fsh_abi_out;");
      }
    } else if (ret === "string") {
      lines.push(
        "  return _abi_take_str(__fsh_abi_out_ptr, __fsh_abi_out_len);",
      );
    } else if (ret.startsWith("struct:")) {
      lines.push(`  return _abi_take_${ret.slice(7)}(__fsh_abi_out);`);
    } else if (fn.throws) {
      lines.push("  return __fsh_abi_out;");
    }

    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}
