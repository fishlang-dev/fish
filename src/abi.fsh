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
import { hostTriple, isBareMetal, isWasm, type Target } from "./target.fsh";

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

// Sanitizes a package name into a C/ABI-safe identifier segment.
export function sanitizePackageIdent(name: string): string {
  let out = "";
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    const isAlpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
    const isDigit = c >= 48 && c <= 57;
    if (isAlpha || isDigit || c === 95) {
      out += name.slice(i as i64, (i + 1) as i64);
    } else {
      out += "_";
    }
  }
  if (out.length === 0) return "pkg";
  const first = out.charCodeAt(0);
  if (first >= 48 && first <= 57) return `p_${out}`;
  return out;
}

export function mangleAbiSymbol(pkgIdent: string, itemName: string): string {
  return `${ABI_SYMBOL_PREFIX}${pkgIdent}_${itemName}`;
}

export function mangleVersionSymbol(pkgIdent: string): string {
  return `${ABI_SYMBOL_PREFIX}${pkgIdent}__version`;
}

export function mangleFingerprintSymbol(pkgIdent: string): string {
  return `${ABI_SYMBOL_PREFIX}${pkgIdent}__fingerprint`;
}

export function mangleFreeSymbol(pkgIdent: string): string {
  return `${ABI_SYMBOL_PREFIX}${pkgIdent}__free`;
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

// Builds a deterministic canonical string over ABI version, target, package, types, and functions.
export function canonicalInterfaceString(
  abiVersion: u32,
  target: string,
  packageName: string,
  types: Ref<AbiStructLayout[]>,
  functions: Ref<AbiFunctionSpec[]>,
): string {
  let lines: string[] = [
    `format=${ABI_FORMAT}`,
    `abi=${abiVersion}`,
    `target=${target}`,
    `pkg=${packageName}`,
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
  | { kind: "alias"; name: string; node: TypeNode }
  | { kind: "interface"; name: string; members: TypeMember[] }
  | { kind: "class"; name: string; frozen: boolean; members: ClassMember[] };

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
          this.ensureStructFromMembers(decl.name, decl.node.members, false, false);
          return `struct:${decl.name}`;
        }
        return this.resolveType(decl.node, allowNullable);
      }
      if (decl.kind === "interface") {
        this.ensureStructFromMembers(decl.name, decl.members, false, false);
        return `struct:${decl.name}`;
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
      if (m.kind !== "field") continue;
      const fName = fieldNameOf(m);
      if (fName === undefined || m.type === undefined) {
        throw new Error(
          `stable ABI: class '${name}' field must have an explicit type annotation`,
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
  let ids: Ids = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(src, ids);
  } catch (e) {
    throw new Error(`stable ABI: parse error: ${(e as { message: string }).message}`);
  }
  const ptrSize = pointerWidthForTriple(targetTriple);
  const pkgIdent = sanitizePackageIdent(pkgName);

  let decls = new Map<string, RawDecl>();
  let exportedFuncs: Func[] = [];

  for (const stmt of program) {
    const inner: Ref<Stmt> = stmt.kind === "export" ? stmt.body : stmt;
    if (inner.kind === "typeAlias" && inner.typeParams.length === 0) {
      decls.set(inner.name, {
        kind: "alias",
        name: inner.name.clone(),
        node: inner.type.clone(),
      });
    } else if (inner.kind === "interface" && inner.typeParams.length === 0) {
      decls.set(inner.name, {
        kind: "interface",
        name: inner.name.clone(),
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
      errorType = tn.kind === "ref" ? tn.name.clone() : "Error";
    }
    functions.push({
      name: fn.name.clone(),
      symbol: mangleAbiSymbol(pkgIdent, fn.name),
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
  const pkgIdent = sanitizePackageIdent(pkgName);
  const canonical = canonicalInterfaceString(
    ABI_VERSION,
    targetTriple,
    pkgName,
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
    versionSymbol: mangleVersionSymbol(pkgIdent),
    fingerprintSymbol: mangleFingerprintSymbol(pkgIdent),
    freeSymbol: mangleFreeSymbol(pkgIdent),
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

// Validates a prebuilt package manifest and its compiled artifact against target, ABI version,
// interface/signature hashes, SHA-256 checksum, and optional expected function signatures.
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

  // Recompute canonical interface digest and verify every function signatureHash.
  const canonical = canonicalInterfaceString(
    manifest.abiVersion,
    manifest.target,
    manifest.packageName,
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
  if (typeDesc.startsWith("struct:")) return abiStructTypeName(typeDesc.slice(7));
  return typeDesc;
}

function defaultValForType(typeDesc: string): string {
  if (typeDesc === "boolean") return "false";
  if (typeDesc === "f32") return "0.0 as f32";
  if (typeDesc === "f64") return "0.0";
  if (isScalar(typeDesc)) return `0 as ${typeDesc}`;
  if (typeDesc === "string") return "new __AbiStr()";
  if (typeDesc.startsWith("struct:")) return `new ${abiStructTypeName(typeDesc.slice(7))}()`;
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
    for (const f of st.fields) {
      lines.push(
        `  ${f.name}: ${cFieldType(f.type)} = ${defaultValForType(f.type)};`,
      );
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
      params.push(`p${i}_ptr: Ptr<u8>`);
      params.push(`p${i}_len: usize`);
    } else if (p.type.startsWith("struct:")) {
      params.push(`p${i}_ptr: Ptr<${abiStructTypeName(p.type.slice(7))}>`);
    } else if (p.type.startsWith("nullable:")) {
      const inner = p.type.slice(9);
      params.push(`p${i}_present: u8`);
      if (inner === "string") {
        params.push(`p${i}_ptr: Ptr<u8>`);
        params.push(`p${i}_len: usize`);
      } else if (inner.startsWith("struct:")) {
        params.push(`p${i}_ptr: Ptr<${abiStructTypeName(inner.slice(7))}>`);
      } else {
        params.push(`p${i}_val: ${inner}`);
      }
    } else {
      params.push(`p${i}: ${p.type}`);
    }
  }
  // Return out-params when return is string, struct, nullable, or when function throws.
  const ret = fn.returns;
  if (ret.startsWith("nullable:")) {
    const inner = ret.slice(9);
    params.push("_out_present: MutPtr<u8>");
    if (inner === "string") {
      params.push("_out_ptr: MutPtr<MutPtr<u8>>");
      params.push("_out_len: MutPtr<usize>");
    } else if (inner.startsWith("struct:")) {
      params.push(`_out: MutPtr<${abiStructTypeName(inner.slice(7))}>`);
    } else {
      params.push(`_out: MutPtr<${inner}>`);
    }
  } else if (ret === "string") {
    params.push("_out_ptr: MutPtr<MutPtr<u8>>");
    params.push("_out_len: MutPtr<usize>");
  } else if (ret.startsWith("struct:")) {
    params.push(`_out: MutPtr<${abiStructTypeName(ret.slice(7))}>`);
  } else if (fn.throws && ret !== "void") {
    params.push(`_out: MutPtr<${ret}>`);
  }
  if (fn.throws) {
    params.push("_err_ptr: MutPtr<MutPtr<u8>>");
    params.push("_err_len: MutPtr<usize>");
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
    "  if (len === 0 || unsafe { ptr as usize } === 0) return \"\";",
    "  let bytes: u8[] = new Array(len as i64).fill(0 as u8);",
    "  unsafe { memcpy(mutPtrOf(bytes[0]), ptr, len); }",
    "  return new TextDecoder().decode(bytes);",
    "}",
    "",
    "function _abi_alloc_str(s: Ref<string>): __AbiStr {",
    "  const encoded = new TextEncoder().encode(s);",
    "  const n: usize = encoded.length;",
    "  let out = new __AbiStr();",
    "  out.len = n;",
    "  if (n === 0) {",
    "    out.ptr = unsafe { nullPtr<u8>() };",
    "    return out;",
    "  }",
    "  const buf = unsafe { malloc(n) };",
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

    lines.push(`function _abi_pack_${st.name}(v: Ref<${st.name}>): ${abiName} {`);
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
  lines.push("  if (unsafe { ptr as usize } !== 0) unsafe { free(ptr); }");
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
        lines.push(`${indent}const _a${i} = _abi_read_str(p${i}_ptr, p${i}_len);`);
        callArgs.push(`_a${i}`);
      } else if (p.type.startsWith("struct:")) {
        const sName = p.type.slice(7);
        const sSize = structSizeByName.get(sName) ?? (1 as usize);
        lines.push(`${indent}let _raw${i} = new ${abiStructTypeName(sName)}();`);
        lines.push(
          `${indent}unsafe { memcpy(mutPtrOf(_raw${i}) as MutPtr<u8>, p${i}_ptr as Ptr<u8>, ${sSize} as usize); }`,
        );
        lines.push(`${indent}const _a${i} = _abi_unpack_${sName}(_raw${i});`);
        callArgs.push(`_a${i}`);
      } else if (p.type.startsWith("nullable:")) {
        const inner = p.type.slice(9);
        const fType = fishTypeOf(p.type);
        lines.push(`${indent}let _a${i}: ${fType} = null;`);
        lines.push(`${indent}if (p${i}_present !== (0 as u8)) {`);
        if (inner === "string") {
          lines.push(
            `${indent}  _a${i} = _abi_read_str(p${i}_ptr, p${i}_len);`,
          );
        } else if (inner.startsWith("struct:")) {
          const sName = inner.slice(7);
          const sSize = structSizeByName.get(sName) ?? (1 as usize);
          lines.push(
            `${indent}  let _raw${i} = new ${abiStructTypeName(sName)}();`,
          );
          lines.push(
            `${indent}  unsafe { memcpy(mutPtrOf(_raw${i}) as MutPtr<u8>, p${i}_ptr as Ptr<u8>, ${sSize} as usize); }`,
          );
          lines.push(
            `${indent}  _a${i} = _abi_unpack_${sName}(_raw${i});`,
          );
        } else {
          lines.push(`${indent}  _a${i} = p${i}_val;`);
        }
        lines.push(`${indent}}`);
        callArgs.push(`_a${i}`);
      } else {
        callArgs.push(`p${i}`);
      }
    }

    const callExpr = `${fn.name}(${callArgs.join(", ")})`;
    const ret = fn.returns;
    if (ret === "void") {
      lines.push(`${indent}${callExpr};`);
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push(`${indent}const _res = ${callExpr};`);
      lines.push(`${indent}if (_res === null) {`);
      lines.push(`${indent}  unsafe { _out_present.write(0 as u8); }`);
      lines.push(`${indent}} else {`);
      lines.push(`${indent}  unsafe { _out_present.write(1 as u8); }`);
      if (inner === "string") {
        lines.push(`${indent}  _abi_write_str(_res, _out_ptr, _out_len);`);
      } else if (inner.startsWith("struct:")) {
        const sName = inner.slice(7);
        const sSize = structSizeByName.get(sName) ?? (1 as usize);
        lines.push(`${indent}  const _packed = _abi_pack_${sName}(_res);`);
        lines.push(
          `${indent}  unsafe { memcpy(_out as MutPtr<u8>, ptrOf(_packed) as Ptr<u8>, ${sSize} as usize); }`,
        );
      } else {
        lines.push(`${indent}  unsafe { _out.write(_res); }`);
      }
      lines.push(`${indent}}`);
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret === "string") {
      lines.push(`${indent}const _res = ${callExpr};`);
      lines.push(`${indent}_abi_write_str(_res, _out_ptr, _out_len);`);
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (ret.startsWith("struct:")) {
      const sName = ret.slice(7);
      const sSize = structSizeByName.get(sName) ?? (1 as usize);
      lines.push(`${indent}const _res = ${callExpr};`);
      lines.push(`${indent}const _packed = _abi_pack_${sName}(_res);`);
      lines.push(
        `${indent}unsafe { memcpy(_out as MutPtr<u8>, ptrOf(_packed) as Ptr<u8>, ${sSize} as usize); }`,
      );
      if (fn.throws) lines.push(`${indent}return 0 as u8;`);
    } else if (fn.throws) {
      lines.push(`${indent}const _res = ${callExpr};`);
      lines.push(`${indent}unsafe { _out.write(_res); }`);
      lines.push(`${indent}return 0 as u8;`);
    } else {
      lines.push(`${indent}return ${callExpr};`);
    }

    if (fn.throws) {
      lines.push("  } catch (_e) {");
      lines.push("    _abi_write_str(_e.message, _err_ptr, _err_len);");
      lines.push("    return 1 as u8;");
      lines.push("  }");
    }
    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}

// Generates the pure-Fish consumer binding module imported by downstream Fish programs.
export function generateConsumerBinding(manifest: Ref<AbiManifest>): string {
  let lines: string[] = [
    `// Generated stable ABI v1 consumer bindings for package '${manifest.packageName}' (${manifest.packageVersion}).`,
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

  // String marshaling + cleanup helpers (zero leaks).
  lines.push(
    "function _abi_take_str(ptr: MutPtr<u8>, len: usize): string {",
  );
  lines.push("  try {");
  lines.push('    if (len === 0 || unsafe { ptr as usize } === 0) return "";');
  lines.push("    let bytes: u8[] = new Array(len as i64).fill(0 as u8);");
  lines.push("    unsafe { memcpy(mutPtrOf(bytes[0]), ptr as Ptr<u8>, len); }");
  lines.push("    return new TextDecoder().decode(bytes);");
  lines.push("  } finally {");
  lines.push(
    `    if (unsafe { ptr as usize } !== 0) unsafe { ${manifest.freeSymbol}(ptr); }`,
  );
  lines.push("  }");
  lines.push("}");
  lines.push("");

  // Struct pack/unpack helpers on consumer side.
  for (const st of manifest.types) {
    const abiName = abiStructTypeName(st.name);
    // Unpack returned ABI struct and free any owned string buffers inside it.
    lines.push(
      `function _abi_take_${st.name}(raw: Ref<${abiName}>): ${st.name} {`,
    );
    let inits: string[] = [];
    for (const f of st.fields) {
      if (f.type === "string") {
        inits.push(
          `${f.name}: _abi_take_str(raw.${f.name}.ptr, raw.${f.name}.len)`,
        );
      } else if (f.type.startsWith("struct:")) {
        inits.push(
          `${f.name}: _abi_take_${f.type.slice(7)}(raw.${f.name})`,
        );
      } else {
        inits.push(`${f.name}: raw.${f.name}`);
      }
    }
    lines.push(`  return { ${inits.join(", ")} };`);
    lines.push("}");
    lines.push("");

    // Pack consumer struct into ABI struct for passing as Ptr<__Abi_Struct>.
    // Any string fields borrow temporary UTF-8 byte arrays kept alive in `pin`.
    lines.push(
      `function _abi_put_${st.name}(v: Ref<${st.name}>, pin: Mut<u8[][]>): ${abiName} {`,
    );
    lines.push(`  let out = new ${abiName}();`);
    for (const f of st.fields) {
      if (f.type === "string") {
        lines.push(`  const _enc_${f.name} = new TextEncoder().encode(v.${f.name});`);
        lines.push(`  const _len_${f.name}: usize = _enc_${f.name}.length;`);
        lines.push(`  pin.push(_enc_${f.name});`);
        lines.push(`  const _idx_${f.name}: usize = pin.length - 1;`);
        lines.push(`  let _s_${f.name} = new __AbiStr();`);
        lines.push(`  _s_${f.name}.len = _len_${f.name};`);
        lines.push(
          `  _s_${f.name}.ptr = _len_${f.name} === 0 ? unsafe { nullPtr<u8>() } : unsafe { ptrOf(pin[_idx_${f.name}]![0]) as MutPtr<u8> };`,
        );
        lines.push(`  out.${f.name} = _s_${f.name};`);
      } else if (f.type.startsWith("struct:")) {
        lines.push(
          `  out.${f.name} = _abi_put_${f.type.slice(7)}(v.${f.name}, pin);`,
        );
      } else {
        lines.push(`  out.${f.name} = v.${f.name};`);
      }
    }
    lines.push("  return out;");
    lines.push("}");
    lines.push("");
  }

  // Runtime ABI version and fingerprint check.
  lines.push("export function verifyAbiRuntime(): void throws Error {");
  lines.push(`  const ver = unsafe { ${manifest.versionSymbol}() };`);
  lines.push(`  if (ver !== (${manifest.abiVersion} as u32)) {`);
  lines.push(
    `    throw new Error(\`stable ABI version mismatch for '${manifest.packageName}': expected ${manifest.abiVersion}, linked binary reported \${ver}\`);`,
  );
  lines.push("  }");
  lines.push(`  const fp = unsafe { ${manifest.fingerprintSymbol}() };`);
  lines.push(`  if (fp !== (0x${manifest.interfaceFingerprint} as u64)) {`);
  lines.push(
    `    throw new Error("stable ABI interface fingerprint mismatch for '${manifest.packageName}'");`,
  );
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

    // Prepare arguments.
    let needsPin = false;
    for (const p of fn.params) {
      const inner = p.type.startsWith("nullable:") ? p.type.slice(9) : p.type;
      if (inner.startsWith("struct:")) needsPin = true;
    }
    if (needsPin) lines.push("  let _pin: u8[][] = [];");

    let callArgs: string[] = [];
    for (let i: usize = 0; i < fn.params.length; i++) {
      const p: Ref<AbiParamSpec> = fn.params[i]!;
      if (p.type === "string") {
        lines.push(`  const _b${i} = new TextEncoder().encode(${p.name});`);
        callArgs.push(
          `_b${i}.length === 0 ? unsafe { nullPtr<u8>() as Ptr<u8> } : ptrOf(_b${i}[0])`,
        );
        callArgs.push(`_b${i}.length`);
      } else if (p.type.startsWith("struct:")) {
        lines.push(
          `  const _s${i} = _abi_put_${p.type.slice(7)}(${p.name}, _pin);`,
        );
        callArgs.push(`ptrOf(_s${i})`);
      } else if (p.type.startsWith("nullable:")) {
        const inner = p.type.slice(9);
        lines.push(
          `  const _has${i}: u8 = ${p.name} === null ? (0 as u8) : (1 as u8);`,
        );
        callArgs.push(`_has${i}`);
        if (inner === "string") {
          lines.push(
            `  const _b${i} = ${p.name} === null ? ([] as u8[]) : new TextEncoder().encode(${p.name});`,
          );
          callArgs.push(
            `_b${i}.length === 0 ? unsafe { nullPtr<u8>() as Ptr<u8> } : ptrOf(_b${i}[0])`,
          );
          callArgs.push(`_b${i}.length`);
        } else if (inner.startsWith("struct:")) {
          const abiName = abiStructTypeName(inner.slice(7));
          lines.push(
            `  const _s${i} = ${p.name} === null ? new ${abiName}() : _abi_put_${inner.slice(7)}(${p.name}, _pin);`,
          );
          callArgs.push(`ptrOf(_s${i})`);
        } else {
          lines.push(
            `  const _v${i}: ${inner} = ${p.name} === null ? (${defaultValForType(inner)}) : ${p.name};`,
          );
          callArgs.push(`_v${i}`);
        }
      } else {
        callArgs.push(p.name.clone());
      }
    }

    // Prepare out-params.
    const ret = fn.returns;
    if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push("  let _out_present: u8 = 0 as u8;");
      callArgs.push("mutPtrOf(_out_present)");
      if (inner === "string") {
        lines.push("  let _out_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };");
        lines.push("  let _out_len: usize = 0;");
        callArgs.push("mutPtrOf(_out_ptr)");
        callArgs.push("mutPtrOf(_out_len)");
      } else if (inner.startsWith("struct:")) {
        const abiName = abiStructTypeName(inner.slice(7));
        lines.push(`  let _out = new ${abiName}();`);
        callArgs.push("mutPtrOf(_out)");
      } else {
        lines.push(`  let _out: ${inner} = ${defaultValForType(inner)};`);
        callArgs.push("mutPtrOf(_out)");
      }
    } else if (ret === "string") {
      lines.push("  let _out_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };");
      lines.push("  let _out_len: usize = 0;");
      callArgs.push("mutPtrOf(_out_ptr)");
      callArgs.push("mutPtrOf(_out_len)");
    } else if (ret.startsWith("struct:")) {
      const abiName = abiStructTypeName(ret.slice(7));
      lines.push(`  let _out = new ${abiName}();`);
      callArgs.push("mutPtrOf(_out)");
    } else if (fn.throws && ret !== "void") {
      lines.push(`  let _out: ${ret} = ${defaultValForType(ret)};`);
      callArgs.push("mutPtrOf(_out)");
    }

    if (fn.throws) {
      lines.push("  let _err_ptr: MutPtr<u8> = unsafe { nullPtr<u8>() };");
      lines.push("  let _err_len: usize = 0;");
      callArgs.push("mutPtrOf(_err_ptr)");
      callArgs.push("mutPtrOf(_err_len)");
      lines.push(
        `  const _status = unsafe { ${fn.symbol}(${callArgs.join(", ")}) };`,
      );
      lines.push("  if (_status !== (0 as u8)) {");
      lines.push("    const _msg = _abi_take_str(_err_ptr, _err_len);");
      lines.push("    throw new Error(_msg);");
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

    // Read return value from out-params.
    if (ret === "void") {
      // nothing to return
    } else if (ret.startsWith("nullable:")) {
      const inner = ret.slice(9);
      lines.push("  if (_out_present === (0 as u8)) return null;");
      if (inner === "string") {
        lines.push("  return _abi_take_str(_out_ptr, _out_len);");
      } else if (inner.startsWith("struct:")) {
        lines.push(`  return _abi_take_${inner.slice(7)}(_out);`);
      } else {
        lines.push("  return _out;");
      }
    } else if (ret === "string") {
      lines.push("  return _abi_take_str(_out_ptr, _out_len);");
    } else if (ret.startsWith("struct:")) {
      lines.push(`  return _abi_take_${ret.slice(7)}(_out);`);
    } else if (fn.throws) {
      lines.push("  return _out;");
    }

    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}
