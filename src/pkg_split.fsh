// Compiler workspace package partition (frontend, std, checker, codegen, tools) and
// interface-fingerprint incremental build planning for multi-package Fish workspaces.
import { readdirSync, readFileSync } from "std:fs";
import { join } from "std:path";
import { sha256Text } from "./abi.fsh";
import { readManifest } from "./manifest.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type ClassNode,
  type Declarator,
  type EnumMember,
  type Func,
  type Interface,
  type Param,
  type Pattern,
  type PropertyName,
  type Specifier,
  type Stmt,
  type TypeAlias,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";

export type CompilerPackageName =
  | "frontend"
  | "std"
  | "checker"
  | "codegen"
  | "tools";

export type CompilerPackageSpec = {
  name: CompilerPackageName;
  description: string;
  dependsOn: CompilerPackageName[];
  seeds: string[];
};

// The five acyclic compiler layers in topological order.
export const COMPILER_PACKAGE_ORDER: CompilerPackageName[] = [
  "frontend",
  "std",
  "checker",
  "codegen",
  "tools",
];

// Canonical 5-layer package partition of fishc's `src/`.
// Each layer may only depend on lower layers; `tools` receives all remaining modules.
export const COMPILER_PACKAGES: CompilerPackageSpec[] = [
  {
    name: "frontend",
    description:
      "Lexer, parser, AST, diagnostics, manifests, workspaces, and syntax utilities",
    dependsOn: [],
    seeds: [
      "parser.fsh",
      "walk.fsh",
      "rebuild.fsh",
      "ast.fsh",
      "nodes.fsh",
      "ids.fsh",
      "idmap.fsh",
      "comments.fsh",
      "toml.fsh",
      "semver.fsh",
      "manifest.fsh",
      "workspace.fsh",
      "namespaces.fsh",
      "typing.fsh",
      "commands.fsh",
      "flat_ast.fsh",
      "astgen.fsh",
      "yaml.fsh",
    ],
  },
  {
    name: "std",
    description:
      "Standard library definitions, Node compat stdlib, regex/unicode tables, and module loader",
    dependsOn: ["frontend"],
    seeds: [
      "std.fsh",
      "nodestd.fsh",
      "regex.fsh",
      "regex_core.fsh",
      "regex_folds.fsh",
      "unicode.fsh",
      "casemap.fsh",
      "uniprops.fsh",
      "emoji.fsh",
    ],
  },
  {
    name: "checker",
    description:
      "Type checker, ownership and move analysis, generics, classes, interfaces, and boundaries",
    dependsOn: ["frontend", "std"],
    seeds: [
      "check.fsh",
      "checkcache.fsh",
      "boundaries.fsh",
      "ownership.fsh",
      "moves.fsh",
      "generics.fsh",
      "classes.fsh",
      "interfaces.fsh",
    ],
  },
  {
    name: "codegen",
    description:
      "HIR/MIR lowering, LLVM IR emission, native/JS/C/WASM/GPU backends, layout, runtime, and stable ABI",
    dependsOn: ["frontend", "std", "checker"],
    seeds: [
      "codegen.fsh",
      "emit.fsh",
      "hir.fsh",
      "mir.fsh",
      "jsgen.fsh",
      "cgen.fsh",
      "native.fsh",
      "arm64.fsh",
      "x86_64.fsh",
      "macho.fsh",
      "macholink.fsh",
      "elf.fsh",
      "wasi.fsh",
      "gpu.fsh",
      "layout.fsh",
      "runtime.fsh",
      "debuginfo.fsh",
      "abi.fsh",
    ],
  },
  {
    name: "tools",
    description:
      "CLI entrypoint, LSP, formatter, docs, survey, porting tools, test runners, and package orchestration",
    dependsOn: ["frontend", "std", "checker", "codegen"],
    seeds: [],
  },
];

export type PackageNode = {
  name: string;
  dir: string;
  files: string[];
  dependsOn: string[];
};

export type WorkspacePackageGraph = {
  rootDir: string;
  packages: PackageNode[];
};

export type PackageSourceFile = {
  path: string;
  src: string;
};

export type PackageFingerprint = {
  name: string;
  sourceHash: string;
  interfaceHash: string;
  fileCount: usize;
};

export type RebuildReason =
  | "cached"
  | "new"
  | "body-changed"
  | "interface-changed"
  | "dependency-interface-changed";

export type PackageRebuildDecision = {
  name: string;
  rebuild: boolean;
  reason: RebuildReason;
  interfaceChanged: boolean;
  triggeredBy: string[];
};

export type RebuildPlan = {
  ok: boolean;
  order: string[];
  decisions: PackageRebuildDecision[];
  toRebuild: string[];
  skipped: string[];
  cycle: string[];
};

export type CrossPackageEdge = {
  fromFile: string;
  fromPackage: CompilerPackageName;
  toFile: string;
  toPackage: CompilerPackageName;
};

export type CompilerPackageSummary = {
  name: CompilerPackageName;
  dependsOn: CompilerPackageName[];
  files: string[];
  internalEdges: usize;
  outgoingEdges: usize;
};

export type CompilerPackageGraphReport = {
  srcDir: string;
  totalFiles: usize;
  assignedFiles: usize;
  unassignedFiles: string[];
  packages: CompilerPackageSummary[];
  crossEdges: CrossPackageEdge[];
  violations: CrossPackageEdge[];
  acyclic: boolean;
};

export type CompilerSplitVerification = {
  ok: boolean;
  report: CompilerPackageGraphReport;
  errors: string[];
};

export type WorkspaceManifestEntry = {
  packageName: string;
  path: string;
  manifestToml: string;
  dependsOn: string[];
  fileCount: usize;
};

export type WorkspacePlan = {
  ok: boolean;
  rootManifestToml: string;
  members: WorkspaceManifestEntry[];
  errors: string[];
};

export type PackageCacheEntry = {
  name: string;
  sourceHash: string;
  interfaceHash: string;
  fileCount: usize;
  abiFingerprint: string;
  libraryPath: string;
  manifestPath: string;
};

function packageRank(name: CompilerPackageName): usize {
  if (name === "frontend") return 0;
  if (name === "std") return 1;
  if (name === "checker") return 2;
  if (name === "codegen") return 3;
  return 4;
}

function sortStrings(xs: Mut<string[]>): void {
  xs.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
}

// Strips `//` and `/* ... */` comments while preserving string literals so import scanning
// never matches commented-out imports.
function stripComments(src: string): string {
  let out: string[] = [];
  let i: usize = 0;
  const n = src.length;
  let chunkStart: usize = 0;
  while (i < n) {
    const c = src.charCodeAt(i);
    // Double or single quoted string literal: keep verbatim.
    if (c === 34 || c === 39) {
      i++;
      while (i < n) {
        const sc = src.charCodeAt(i);
        if (sc === 92) {
          i += 2;
          continue;
        }
        i++;
        if (sc === c) break;
      }
      continue;
    }
    // Template literal: skip to closing backtick (good enough for top-level import scanning).
    if (c === 96) {
      i++;
      while (i < n) {
        const sc = src.charCodeAt(i);
        if (sc === 92) {
          i += 2;
          continue;
        }
        i++;
        if (sc === 96) break;
      }
      continue;
    }
    if (c === 47 && i + 1 < n) {
      const next = src.charCodeAt(i + 1);
      if (next === 47) {
        if (i > chunkStart) out.push(src.slice(chunkStart as i64, i as i64));
        i += 2;
        while (i < n && src.charCodeAt(i) !== 10) i++;
        chunkStart = i;
        continue;
      }
      if (next === 42) {
        if (i > chunkStart) out.push(src.slice(chunkStart as i64, i as i64));
        i += 2;
        while (i + 1 < n) {
          if (src.charCodeAt(i) === 42 && src.charCodeAt(i + 1) === 47) {
            i += 2;
            break;
          }
          i++;
        }
        out.push(" ");
        chunkStart = i;
        continue;
      }
    }
    i++;
  }
  if (chunkStart < n) out.push(src.slice(chunkStart as i64, n as i64));
  return out.join("");
}

// Extracts deduplicated, sorted relative `./*.fsh` import/re-export targets from Fish source.
export function extractRelativeImports(src: string): string[] {
  const cleaned = stripComments(src);
  let seen = new Set<string>();
  // Scan statement-by-statement for `from "./..."` or `import "./..."` to avoid greedy cross-statement matches.
  const lines = cleaned.split("\n");
  let buf = "";
  let inStmt = false;
  let stmts: string[] = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (
      !inStmt &&
      (trimmed.startsWith("import ") ||
        trimmed.startsWith("import{") ||
        trimmed.startsWith("export ") ||
        trimmed.startsWith("export{"))
    ) {
      inStmt = true;
      buf = trimmed;
      if (trimmed.includes(";")) {
        stmts.push(buf);
        buf = "";
        inStmt = false;
      }
    } else if (inStmt) {
      buf = `${buf} ${trimmed}`;
      if (trimmed.includes(";")) {
        stmts.push(buf);
        buf = "";
        inStmt = false;
      }
    }
  }
  if (inStmt && buf.length > 0) stmts.push(buf);

  for (const st of stmts) {
    const spec = extractRelativeSpecifier(st);
    if (spec !== undefined) seen.add(spec!);
  }
  let result = [...seen];
  sortStrings(result);
  return result;
}

function extractRelativeSpecifier(st: string): string | undefined {
  let startIdx = st.indexOf("from ");
  if (startIdx < 0) {
    if (!st.startsWith("import ")) return undefined;
    startIdx = 0;
  }
  let dq = st.indexOf('"./', startIdx);
  let sq = st.indexOf("'./", startIdx);
  let qIdx: i64 = -1;
  let quote = '"';
  if (dq >= 0 && (sq < 0 || dq < sq)) {
    qIdx = dq;
    quote = '"';
  } else if (sq >= 0) {
    qIdx = sq;
    quote = "'";
  }
  if (qIdx < 0) return undefined;
  const endIdx = st.indexOf(quote, qIdx + 3);
  if (endIdx < 0) return undefined;
  const target = st.slice(qIdx + 3, endIdx);
  if (!target.endsWith(".fsh")) return undefined;
  return target;
}

// --- Canonical AST interface signature serialization (bodies and private items ignored) ---

function canonicalPropName(name: Ref<PropertyName>): string {
  if (typeof name === "string") return name;
  return `[expr:${name.kind}]`;
}

function canonicalTypeParams(tps: Ref<TypeParam[]>): string {
  if (tps.length === 0) return "";
  let parts: string[] = [];
  for (const tp of tps) {
    let s = tp.modifiers.length > 0 ? `${tp.modifiers.join(" ")} ` : "";
    s += tp.name;
    if (tp.constraint !== undefined) {
      s += ` extends ${canonicalType(tp.constraint!)}`;
    }
    if (tp.default !== undefined) {
      s += ` = ${canonicalType(tp.default!)}`;
    }
    parts.push(s);
  }
  return `<${parts.join(",")}>`;
}

function canonicalPattern(pat: Ref<Pattern>): string {
  if (pat.kind === "ident") return pat.name;
  if (pat.kind === "wildcard") return "_";
  if (pat.kind === "object") {
    let props: string[] = [];
    for (const p of pat.props) {
      props.push(`${canonicalPropName(p.key)}:${canonicalPattern(p.value)}`);
    }
    if (pat.rest !== undefined) props.push(`...${canonicalPattern(pat.rest!)}`);
    return `{${props.join(",")}}`;
  }
  if (pat.kind === "array") {
    let elems: string[] = [];
    for (const el of pat.elements) {
      elems.push(el === undefined ? "" : canonicalPattern(el!));
    }
    if (pat.rest !== undefined) elems.push(`...${canonicalPattern(pat.rest!)}`);
    return `[${elems.join(",")}]`;
  }
  if (pat.kind === "default") return `${canonicalPattern(pat.target)}=default`;
  if (pat.kind === "typed") {
    return `${canonicalPattern(pat.target)}:${canonicalType(pat.type)}`;
  }
  return pat.kind;
}

function canonicalParams(params: Ref<Param[]>): string {
  let parts: string[] = [];
  for (const p of params) {
    let s = "";
    if (p.comptime) s += "comptime ";
    if (p.modifiers.length > 0) s += `${p.modifiers.join(" ")} `;
    if (p.rest) s += "...";
    s += canonicalPattern(p.pattern);
    if (p.optional) s += "?";
    if (p.type !== undefined) s += `:${canonicalType(p.type!)}`;
    if (p.default !== undefined) s += "=default";
    parts.push(s);
  }
  return `(${parts.join(",")})`;
}

function canonicalTypeMember(m: Ref<TypeMember>): string {
  if (m.kind === "property") {
    const ro = m.readonly ? "readonly " : "";
    const opt = m.optional ? "?" : "";
    const ty = m.type !== undefined ? canonicalType(m.type!) : "any";
    return `${ro}${canonicalPropName(m.name)}${opt}:${ty}`;
  }
  if (m.kind === "method") {
    const st = m.static === true ? "static " : "";
    const opt = m.optional ? "?" : "";
    const ret = m.returns !== undefined ? canonicalType(m.returns!) : "void";
    const thr =
      m.throws !== undefined ? ` throws ${canonicalType(m.throws!)}` : "";
    return `${st}${canonicalPropName(m.name)}${opt}${canonicalTypeParams(m.typeParams)}${canonicalParams(m.params)}:${ret}${thr}`;
  }
  if (m.kind === "call") {
    const ret = m.returns !== undefined ? canonicalType(m.returns!) : "any";
    return `call${canonicalTypeParams(m.typeParams)}${canonicalParams(m.params)}:${ret}`;
  }
  if (m.kind === "construct") {
    const ret = m.returns !== undefined ? canonicalType(m.returns!) : "any";
    return `construct${canonicalTypeParams(m.typeParams)}${canonicalParams(m.params)}:${ret}`;
  }
  if (m.kind === "index") {
    const ro = m.readonly ? "readonly " : "";
    return `${ro}[${canonicalParams(m.params)}]:${canonicalType(m.type)}`;
  }
  if (m.kind === "get") {
    const ret = m.returns !== undefined ? canonicalType(m.returns!) : "any";
    return `get ${canonicalPropName(m.name)}${canonicalParams(m.params)}:${ret}`;
  }
  if (m.kind === "set") {
    const ret = m.returns !== undefined ? canonicalType(m.returns!) : "any";
    return `set ${canonicalPropName(m.name)}${canonicalParams(m.params)}:${ret}`;
  }
  return "member";
}

function canonicalType(t: Ref<TypeNode>): string {
  if (t.kind === "ref") {
    if (t.args.length === 0) return t.name;
    let args: string[] = [];
    for (const a of t.args) args.push(canonicalType(a));
    return `${t.name}<${args.join(",")}>`;
  }
  if (t.kind === "literal") {
    const v = t.value.clone();
    if (v.kind === "string") return JSON.stringify(v.value);
    if (v.kind === "int") return `${v.value}`;
    if (v.kind === "float") return `${v.value}`;
    if (v.kind === "bool") return v.value ? "true" : "false";
    if (v.kind === "null") return "null";
    return `lit:${v.kind}`;
  }
  if (t.kind === "array") return `${canonicalType(t.element)}[]`;
  if (t.kind === "tuple") {
    let els: string[] = [];
    for (const e of t.elements) {
      let s = e.rest ? "..." : "";
      if (e.name !== undefined) s += `${e.name!}:`;
      s += canonicalType(e.type);
      if (e.optional) s += "?";
      els.push(s);
    }
    return `[${els.join(",")}]`;
  }
  if (t.kind === "object") {
    let ms: string[] = [];
    for (const m of t.members) ms.push(canonicalTypeMember(m));
    return `{${ms.join(";")}}`;
  }
  if (t.kind === "function") {
    const prefix = t.construct ? "new " : "";
    const thr =
      t.throws !== undefined ? ` throws ${canonicalType(t.throws!)}` : "";
    return `${prefix}${canonicalTypeParams(t.typeParams)}${canonicalParams(t.params)}=>${canonicalType(t.returns)}${thr}`;
  }
  if (t.kind === "union" || t.kind === "intersection") {
    let parts: string[] = [];
    for (const sub of t.types) parts.push(canonicalType(sub));
    return `(${parts.join(t.kind === "union" ? "|" : "&")})`;
  }
  if (t.kind === "operator") return `${t.op} ${canonicalType(t.type)}`;
  if (t.kind === "indexed") {
    return `${canonicalType(t.object)}[${canonicalType(t.index)}]`;
  }
  if (t.kind === "query") return `typeof ${canonicalType(t.target)}`;
  if (t.kind === "import") {
    const nm = t.name !== undefined ? `.${t.name!}` : "";
    return `import(${t.module})${nm}`;
  }
  if (t.kind === "conditional") {
    return `${canonicalType(t.check)} extends ${canonicalType(t.extends)}?${canonicalType(t.then)}:${canonicalType(t.else)}`;
  }
  if (t.kind === "infer") {
    const c =
      t.constraint !== undefined ? ` extends ${canonicalType(t.constraint!)}` : "";
    return `infer ${t.name}${c}`;
  }
  if (t.kind === "template") {
    let parts: string[] = [];
    for (let i: usize = 0; i < t.quasis.length; i++) {
      parts.push(t.quasis[i]!);
      if (i < t.types.length) parts.push(`\${${canonicalType(t.types[i]!)}}`);
    }
    return `\`${parts.join("")}\``;
  }
  if (t.kind === "mapped") {
    const ty = t.type !== undefined ? canonicalType(t.type!) : "any";
    return `{[${t.name} in ${canonicalType(t.constraint)}]:${ty}}`;
  }
  if (t.kind === "predicate") {
    const a = t.asserts ? "asserts " : "";
    const ty = t.type !== undefined ? ` is ${canonicalType(t.type!)}` : "";
    return `${a}${t.name}${ty}`;
  }
  return "unknown";
}

function canonicalFuncSignature(fn: Ref<Func>): string {
  const asyncTag = fn.async ? "async " : "";
  const genTag = fn.generator ? "*" : "";
  const ret =
    fn.returnType !== undefined ? canonicalType(fn.returnType!) : "inferred";
  const thr =
    fn.throws !== undefined ? ` throws ${canonicalType(fn.throws!)}` : "";
  return `fn ${asyncTag}${genTag}${fn.name}${canonicalTypeParams(fn.typeParams)}${canonicalParams(fn.params)}:${ret}${thr}`;
}

function isPrivateMember(m: Ref<ClassMember>): boolean {
  for (const mod of m.modifiers) {
    if (mod === "private") return true;
  }
  if (m.kind === "field") {
    const nm = m.name.clone();
    if (typeof nm === "string" && nm.startsWith("#")) return true;
  } else if (m.kind === "method") {
    const nm = m.name.clone();
    if (typeof nm === "string" && nm.startsWith("#")) return true;
  } else if (m.kind === "get" || m.kind === "set") {
    const nm = m.name.clone();
    if (typeof nm === "string" && nm.startsWith("#")) return true;
  }
  return false;
}

function canonicalClassMember(m: Ref<ClassMember>): string | undefined {
  if (m.kind === "staticBlock") return undefined;
  if (isPrivateMember(m)) return undefined;
  const mods = m.modifiers.length > 0 ? `${m.modifiers.join(" ")} ` : "";
  if (m.kind === "field") {
    const opt = m.optional ? "?" : "";
    const ty = m.type !== undefined ? canonicalType(m.type!) : "inferred";
    return `${mods}field ${canonicalPropName(m.name)}${opt}:${ty}`;
  }
  if (m.kind === "method") {
    const opt = m.optional ? "?" : "";
    const ret =
      m.returnType !== undefined ? canonicalType(m.returnType!) : "inferred";
    const thr =
      m.throws !== undefined ? ` throws ${canonicalType(m.throws!)}` : "";
    return `${mods}method ${canonicalPropName(m.name)}${opt}${canonicalTypeParams(m.typeParams)}${canonicalParams(m.params)}:${ret}${thr}`;
  }
  if (m.kind === "constructor") {
    const thr =
      m.throws !== undefined ? ` throws ${canonicalType(m.throws!)}` : "";
    return `${mods}constructor${canonicalParams(m.params)}${thr}`;
  }
  if (m.kind === "get") {
    const ret =
      m.returnType !== undefined ? canonicalType(m.returnType!) : "inferred";
    const thr =
      m.throws !== undefined ? ` throws ${canonicalType(m.throws!)}` : "";
    return `${mods}get ${canonicalPropName(m.name)}${canonicalParams(m.params)}:${ret}${thr}`;
  }
  if (m.kind === "set") {
    const ret =
      m.returnType !== undefined ? canonicalType(m.returnType!) : "inferred";
    const thr =
      m.throws !== undefined ? ` throws ${canonicalType(m.throws!)}` : "";
    return `${mods}set ${canonicalPropName(m.name)}${canonicalParams(m.params)}:${ret}${thr}`;
  }
  if (m.kind === "index") {
    return `${mods}index[${canonicalParams(m.params)}]:${canonicalType(m.type)}`;
  }
  return undefined;
}

function canonicalClassSignature(cls: Ref<ClassNode>, src: string): string {
  const abs = cls.abstract ? "abstract " : "";
  const nm = cls.name ?? "<default>";
  const ext =
    cls.extends !== undefined
      ? ` extends ${src.slice(cls.extends!.start as i64, cls.extends!.end as i64).trim()}`
      : "";
  let impls: string[] = [];
  for (const imp of cls.implements) impls.push(canonicalType(imp));
  const implStr = impls.length > 0 ? ` implements ${impls.join(",")}` : "";
  let ms: string[] = [];
  for (const m of cls.members) {
    const sig = canonicalClassMember(m);
    if (sig !== undefined) ms.push(sig!);
  }
  return `class ${abs}${nm}${canonicalTypeParams(cls.typeParams)}${ext}${implStr}{${ms.join(";")}}`;
}

function canonicalInterfaceSignature(iface: Ref<Interface>): string {
  let exts: string[] = [];
  for (const e of iface.extends) exts.push(canonicalType(e));
  const extStr = exts.length > 0 ? ` extends ${exts.join(",")}` : "";
  let ms: string[] = [];
  for (const m of iface.members) ms.push(canonicalTypeMember(m));
  return `interface ${iface.name}${canonicalTypeParams(iface.typeParams)}${extStr}{${ms.join(";")}}`;
}

function canonicalTypeAliasSignature(ta: Ref<TypeAlias>): string {
  return `type ${ta.name}${canonicalTypeParams(ta.typeParams)}=${canonicalType(ta.type)}`;
}

function canonicalEnumSignature(
  name: string,
  isConst: boolean,
  typeParams: Ref<TypeParam[]>,
  members: Ref<EnumMember[]>,
  src: string,
): string {
  let ms: string[] = [];
  for (const m of members) {
    let s = m.name;
    if (m.payload !== undefined && m.payload!.length > 0) {
      let ps: string[] = [];
      for (const p of m.payload!) ps.push(canonicalType(p));
      s += `(${ps.join(",")})`;
    }
    if (m.init !== undefined) {
      s += `=${src.slice(m.init!.start as i64, m.init!.end as i64).trim()}`;
    }
    ms.push(s);
  }
  return `${isConst ? "const " : ""}enum ${name}${canonicalTypeParams(typeParams)}{${ms.join(",")}}`;
}

function canonicalDeclarator(
  keyword: string,
  d: Ref<Declarator>,
  src: string,
): string {
  const target = canonicalPattern(d.target);
  if (d.type !== undefined) {
    return `${keyword} ${target}:${canonicalType(d.type!)}`;
  }
  if (d.init !== undefined) {
    const val = src.slice(d.init!.start as i64, d.init!.end as i64).trim();
    return `${keyword} ${target}=${val}`;
  }
  return `${keyword} ${target}`;
}

function canonicalSpecifier(sp: Ref<Specifier>): string {
  const ty = sp.typeOnly ? "type " : "";
  const al = sp.alias !== undefined ? ` as ${sp.alias!}` : "";
  return `${ty}${sp.name}${al}`;
}

function collectExportedDecl(
  decl: Ref<Stmt>,
  src: string,
  out: Mut<string[]>,
): void {
  if (decl.kind === "function") {
    out.push(canonicalFuncSignature(decl));
    return;
  }
  if (decl.kind === "class") {
    out.push(canonicalClassSignature(decl, src));
    return;
  }
  if (decl.kind === "interface") {
    out.push(canonicalInterfaceSignature(decl));
    return;
  }
  if (decl.kind === "typeAlias") {
    out.push(canonicalTypeAliasSignature(decl));
    return;
  }
  if (decl.kind === "enum") {
    out.push(
      canonicalEnumSignature(
        decl.name,
        decl.const,
        decl.typeParams,
        decl.members,
        src,
      ),
    );
    return;
  }
  if (decl.kind === "let") {
    for (const d of decl.declarations) {
      out.push(canonicalDeclarator(decl.keyword, d, src));
    }
    return;
  }
  if (decl.kind === "declare") {
    let inner: string[] = [];
    collectExportedDecl(decl.body, src, inner);
    for (const item of inner) out.push(`declare ${item}`);
    return;
  }
  if (decl.kind === "namespace") {
    let inner: string[] = [];
    if (decl.body !== undefined) {
      for (const s of decl.body!) {
        if (s.kind === "export") collectExportedDecl(s.body, src, inner);
      }
    }
    sortStrings(inner);
    out.push(`namespace ${decl.name}{${inner.join(";")}}`);
  }
}

// Computes the canonical exported interface signature for a single Fish source file.
// Function bodies, method bodies, comments, whitespace, and non-exported private items
// are excluded so body-only edits produce an identical signature.
export function computeFileInterfaceSignature(src: string): string {
  let ids: Ids = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(src, ids);
  } catch (_e) {
    // If a file cannot be parsed, fall back to hashing raw source so invalidation is safe.
    return `raw:${sha256Text(src)}`;
  }
  let sigs: string[] = [];
  for (const s of program) {
    if (s.kind === "export") {
      collectExportedDecl(s.body, src, sigs);
    } else if (s.kind === "exportNamed") {
      let sps: string[] = [];
      for (const sp of s.specifiers) sps.push(canonicalSpecifier(sp));
      sortStrings(sps);
      const ty = s.typeOnly ? "type " : "";
      const mod = s.module !== undefined ? ` from ${s.module!}` : "";
      sigs.push(`exportNamed ${ty}{${sps.join(",")}}${mod}`);
    } else if (s.kind === "exportAll") {
      const ty = s.typeOnly ? "type " : "";
      const al = s.alias !== undefined ? ` as ${s.alias!}` : "";
      sigs.push(`exportAll ${ty}*${al} from ${s.module}`);
    } else if (s.kind === "exportDefault") {
      if (s.declaration !== undefined) {
        let inner: string[] = [];
        collectExportedDecl(s.declaration!, src, inner);
        sigs.push(`exportDefault ${inner.join(";")}`);
      } else if (s.value !== undefined) {
        sigs.push(
          `exportDefault ${src.slice(s.value!.start as i64, s.value!.end as i64).trim()}`,
        );
      }
    }
  }
  sortStrings(sigs);
  return sigs.join("\n");
}

// Computes both the full source digest and the public-interface-only digest for a package.
export function computePackageInterfaceHash(
  name: string,
  files: Ref<PackageSourceFile[]>,
): PackageFingerprint {
  let sorted: PackageSourceFile[] = [];
  for (const f of files) sorted.push(f.clone());
  sorted.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));

  let srcParts: string[] = [];
  let ifaceParts: string[] = [];
  for (const f of sorted) {
    srcParts.push(`FILE:${f.path}\n${sha256Text(f.src)}`);
    ifaceParts.push(
      `IFACE:${f.path}\n${computeFileInterfaceSignature(f.src)}`,
    );
  }
  return {
    name: name.clone(),
    sourceHash: sha256Text(srcParts.join("\n---\n")),
    interfaceHash: sha256Text(ifaceParts.join("\n---\n")),
    fileCount: sorted.length,
  };
}

// Reads package files from disk under `dir` and computes the package fingerprint.
/** @throws {IoError} */
export function computePackageInterfaceHashFromDir(
  name: string,
  dir: string,
  relFiles: Ref<string[]>,
): PackageFingerprint {
  let loaded: PackageSourceFile[] = [];
  for (const rel of relFiles) {
    loaded.push({
      path: rel.clone(),
      src: readFileSync(join(dir, rel), "utf8"),
    });
  }
  return computePackageInterfaceHash(name, loaded);
}

// --- General workspace package DAG topological sort & incremental rebuild planner ---

export function topologicalSortPackages(graph: Ref<WorkspacePackageGraph>): {
  ok: boolean;
  order: string[];
  cycle: string[];
} {
  let names = new Set<string>();
  for (const p of graph.packages) names.add(p.name);

  let inDegree = new Map<string, usize>();
  let dependents = new Map<string, string[]>();
  for (const p of graph.packages) {
    inDegree.set(p.name, 0);
    dependents.set(p.name, []);
  }
  for (const p of graph.packages) {
    let seenDeps = new Set<string>();
    for (const d of p.dependsOn) {
      if (!names.has(d) || seenDeps.has(d)) continue;
      seenDeps.add(d);
      inDegree.set(p.name, (inDegree.get(p.name) ?? 0) + 1);
      dependents.get(d)!.push(p.name);
    }
  }

  let ready: string[] = [];
  for (const [k, deg] of inDegree) {
    if (deg === 0) ready.push(k);
  }
  sortStrings(ready);

  let order: string[] = [];
  while (ready.length > 0) {
    const curr = ready.shift()!;
    order.push(curr);
    const nexts = dependents.get(curr);
    if (nexts !== undefined) {
      let added = false;
      for (const dep of nexts) {
        const nextDeg = (inDegree.get(dep) ?? 1) - 1;
        inDegree.set(dep, nextDeg);
        if (nextDeg === 0) {
          ready.push(dep);
          added = true;
        }
      }
      if (added) sortStrings(ready);
    }
  }

  if (order.length < graph.packages.length) {
    let visited = new Set<string>([...order]);
    let cycle: string[] = [];
    for (const p of graph.packages) {
      if (!visited.has(p.name)) cycle.push(p.name);
    }
    sortStrings(cycle);
    return { ok: false, order, cycle };
  }
  return { ok: true, order, cycle: [] };
}

// Plans an incremental package rebuild across `graph` comparing `prev` and `curr` fingerprints.
// Body-only edits rebuild only the edited package; exported interface edits rebuild the edited
// package and its transitive dependents while skipping unrelated sibling packages.
export function planPackageRebuild(
  graph: Ref<WorkspacePackageGraph>,
  prev: Ref<Map<string, PackageFingerprint>>,
  curr: Ref<Map<string, PackageFingerprint>>,
): RebuildPlan {
  const topo = topologicalSortPackages(graph);
  if (!topo.ok) {
    return {
      ok: false,
      order: topo.order,
      decisions: [],
      toRebuild: [],
      skipped: [],
      cycle: topo.cycle,
    };
  }

  let byName = new Map<string, usize>();
  for (let i: usize = 0; i < graph.packages.length; i++) {
    byName.set(graph.packages[i]!.name, i);
  }

  // Packages whose public interface changed, or that transitively depend on one.
  let ifaceInvalidated = new Map<string, string[]>();
  let decisions: PackageRebuildDecision[] = [];
  let toRebuild: string[] = [];
  let skipped: string[] = [];

  for (const pkgName of topo.order) {
    const idx = byName.get(pkgName);
    if (idx === undefined) continue;
    const node: Ref<PackageNode> = graph.packages[idx!]!;
    const prevFp = prev.get(pkgName);
    const currFp = curr.get(pkgName);

    // Collect upstream packages whose interface change reaches this package.
    let triggers = new Set<string>();
    for (const dep of node.dependsOn) {
      const depTriggers = ifaceInvalidated.get(dep);
      if (depTriggers !== undefined) {
        for (const t of depTriggers) triggers.add(t);
      }
    }
    let triggeredBy = [...triggers];
    sortStrings(triggeredBy);

    if (prevFp === undefined || currFp === undefined) {
      ifaceInvalidated.set(pkgName, [pkgName]);
      decisions.push({
        name: pkgName,
        rebuild: true,
        reason: "new",
        interfaceChanged: true,
        triggeredBy,
      });
      toRebuild.push(pkgName);
      continue;
    }

    const sourceChanged = prevFp!.sourceHash !== currFp!.sourceHash;
    const ifaceChanged = prevFp!.interfaceHash !== currFp!.interfaceHash;

    if (ifaceChanged) {
      let prop = new Set<string>([...triggeredBy]);
      prop.add(pkgName);
      let propList = [...prop];
      sortStrings(propList);
      ifaceInvalidated.set(pkgName, propList);
      decisions.push({
        name: pkgName,
        rebuild: true,
        reason: "interface-changed",
        interfaceChanged: true,
        triggeredBy,
      });
      toRebuild.push(pkgName);
      continue;
    }

    if (triggeredBy.length > 0) {
      ifaceInvalidated.set(pkgName, [...triggeredBy]);
      decisions.push({
        name: pkgName,
        rebuild: true,
        reason: "dependency-interface-changed",
        interfaceChanged: false,
        triggeredBy,
      });
      toRebuild.push(pkgName);
      continue;
    }

    if (sourceChanged) {
      // Body-only edit: rebuild this package, do NOT invalidate downstream dependents.
      decisions.push({
        name: pkgName,
        rebuild: true,
        reason: "body-changed",
        interfaceChanged: false,
        triggeredBy: [],
      });
      toRebuild.push(pkgName);
      continue;
    }

    decisions.push({
      name: pkgName,
      rebuild: false,
      reason: "cached",
      interfaceChanged: false,
      triggeredBy: [],
    });
    skipped.push(pkgName);
  }

  return {
    ok: true,
    order: topo.order,
    decisions,
    toRebuild,
    skipped,
    cycle: [],
  };
}

// --- Real compiler `src/` 5-package partition & verification ---

function reachableFiles(
  seeds: Ref<string[]>,
  allFiles: Ref<Set<string>>,
  edges: Ref<Map<string, string[]>>,
): Set<string> {
  let seen = new Set<string>();
  let queue: string[] = [];
  for (const s of seeds) {
    if (allFiles.has(s) && !seen.has(s)) {
      seen.add(s);
      queue.push(s);
    }
  }
  let head: usize = 0;
  while (head < queue.length) {
    const u = queue[head]!;
    head++;
    const deps = edges.get(u);
    if (deps === undefined) continue;
    for (const v of deps) {
      if (allFiles.has(v) && !seen.has(v)) {
        seen.add(v);
        queue.push(v);
      }
    }
  }
  return seen;
}

// Inspects `srcDir`'s real import graph, partitions 100% of `*.fsh` files into the 5 compiler
// workspace packages (`frontend`, `std`, `checker`, `codegen`, `tools`), and verifies acyclicity
// and downward-only cross-package edges.
/** @throws {IoError} */
export function checkCompilerPackageGraph(
  srcDir: string,
): CompilerPackageGraphReport {
  let files: string[] = [];
  for (const entry of readdirSync(srcDir)) {
    if (entry.endsWith(".fsh")) files.push(entry);
  }
  sortStrings(files);
  let fileSet = new Set<string>([...files]);

  let edges = new Map<string, string[]>();
  for (const f of files) {
    const src = readFileSync(join(srcDir, f), "utf8");
    const rawDeps = extractRelativeImports(src);
    let filtered: string[] = [];
    for (const d of rawDeps) {
      if (d !== f && fileSet.has(d)) filtered.push(d);
    }
    edges.set(f, filtered);
  }

  let pkgByFile = new Map<string, CompilerPackageName>();
  let filesByPkg = new Map<CompilerPackageName, string[]>();
  for (const name of COMPILER_PACKAGE_ORDER) {
    filesByPkg.set(name, []);
  }

  // Partition lower four layers by transitive closure of their canonical seeds so every
  // dependency of a lower layer stays in that layer or below.
  for (const spec of COMPILER_PACKAGES) {
    if (spec.name === "tools") continue;
    const reached = reachableFiles(spec.seeds, fileSet, edges);
    let assigned: string[] = [];
    for (const f of reached) {
      if (!pkgByFile.has(f)) {
        pkgByFile.set(f, spec.name);
        assigned.push(f);
      }
    }
    sortStrings(assigned);
    filesByPkg.set(spec.name, assigned);
  }

  // Remaining files belong to `tools`.
  let toolsFiles: string[] = [];
  for (const f of files) {
    if (!pkgByFile.has(f)) {
      pkgByFile.set(f, "tools");
      toolsFiles.push(f);
    }
  }
  sortStrings(toolsFiles);
  filesByPkg.set("tools", toolsFiles);

  let internalCounts = new Map<CompilerPackageName, usize>();
  let outgoingCounts = new Map<CompilerPackageName, usize>();
  for (const name of COMPILER_PACKAGE_ORDER) {
    internalCounts.set(name, 0);
    outgoingCounts.set(name, 0);
  }

  let crossEdges: CrossPackageEdge[] = [];
  let violations: CrossPackageEdge[] = [];
  for (const f of files) {
    const fromPkg = pkgByFile.get(f)!;
    const fromRank = packageRank(fromPkg);
    const deps = edges.get(f) ?? [];
    for (const d of deps) {
      const toPkg = pkgByFile.get(d)!;
      const toRank = packageRank(toPkg);
      if (fromPkg === toPkg) {
        internalCounts.set(fromPkg, (internalCounts.get(fromPkg) ?? 0) + 1);
      } else {
        outgoingCounts.set(fromPkg, (outgoingCounts.get(fromPkg) ?? 0) + 1);
        const edge: CrossPackageEdge = {
          fromFile: f,
          fromPackage: fromPkg,
          toFile: d,
          toPackage: toPkg,
        };
        crossEdges.push(edge.clone());
        if (toRank > fromRank) {
          violations.push(edge);
        }
      }
    }
  }

  let summaries: CompilerPackageSummary[] = [];
  for (const spec of COMPILER_PACKAGES) {
    summaries.push({
      name: spec.name,
      dependsOn: [...spec.dependsOn],
      files: [...(filesByPkg.get(spec.name) ?? [])],
      internalEdges: internalCounts.get(spec.name) ?? 0,
      outgoingEdges: outgoingCounts.get(spec.name) ?? 0,
    });
  }

  let unassigned: string[] = [];
  for (const f of files) {
    if (!pkgByFile.has(f)) unassigned.push(f);
  }

  const acyclic = violations.length === 0;
  return {
    srcDir: srcDir.clone(),
    totalFiles: files.length,
    assignedFiles: pkgByFile.size,
    unassignedFiles: unassigned,
    packages: summaries,
    crossEdges,
    violations,
    acyclic,
  };
}

// Converts a `CompilerPackageGraphReport` into a general `WorkspacePackageGraph`.
export function compilerReportToWorkspaceGraph(
  report: Ref<CompilerPackageGraphReport>,
): WorkspacePackageGraph {
  let packages: PackageNode[] = [];
  for (const pkg of report.packages) {
    packages.push({
      name: pkg.name,
      dir: report.srcDir.clone(),
      files: [...pkg.files],
      dependsOn: [...pkg.dependsOn],
    });
  }
  return {
    rootDir: report.srcDir.clone(),
    packages,
  };
}

// Verifies the 5-package compiler split: 100% file coverage, all 5 layers non-empty,
// zero upward-layer violations, and acyclic topological order.
/** @throws {IoError} */
export function verifyCompilerSplit(
  srcDir: string,
): CompilerSplitVerification {
  const report = checkCompilerPackageGraph(srcDir);
  let errors: string[] = [];
  if (report.totalFiles === 0) {
    errors.push(`no .fsh source files found in '${srcDir}'`);
  }
  if (report.unassignedFiles.length > 0) {
    errors.push(
      `${report.unassignedFiles.length} unassigned compiler source file(s): ${report.unassignedFiles.join(", ")}`,
    );
  }
  if (report.violations.length > 0) {
    for (const v of report.violations) {
      errors.push(
        `upward cross-package import: ${v.fromPackage}/${v.fromFile} -> ${v.toPackage}/${v.toFile}`,
      );
    }
  }
  for (const pkg of report.packages) {
    if (pkg.files.length === 0) {
      errors.push(`compiler package '${pkg.name}' has 0 assigned files`);
    }
  }
  const graph = compilerReportToWorkspaceGraph(report);
  const topo = topologicalSortPackages(graph);
  if (!topo.ok) {
    errors.push(`compiler package DAG is cyclic: ${topo.cycle.join(", ")}`);
  }
  return {
    ok: errors.length === 0,
    report,
    errors,
  };
}

// Generates and validates a workspace `fish.toml` plan for the 5-layer compiler split.
/** @throws {IoError} */
export function generateWorkspacePlan(srcDir: string): WorkspacePlan {
  const verified = verifyCompilerSplit(srcDir);
  let errors: string[] = [...verified.errors];

  const memberPaths = COMPILER_PACKAGE_ORDER.map((n) => `packages/${n}`);
  const rootManifestToml = [
    "[workspace]",
    `members = [${memberPaths.map((p) => `"${p}"`).join(", ")}]`,
    "",
  ].join("\n");

  let members: WorkspaceManifestEntry[] = [];
  for (const pkg of verified.report.packages) {
    const pkgFullName = `fishc-${pkg.name}`;
    let lines: string[] = [
      "[package]",
      `name = "${pkgFullName}"`,
      'version = "0.1.0"',
      pkg.name === "tools" ? 'entry = "src/main.fsh"' : 'lib = "src/lib.fsh"',
      "",
    ];
    if (pkg.dependsOn.length > 0) {
      lines.push("[dependencies]");
      for (const dep of pkg.dependsOn) {
        lines.push(`fishc-${dep} = { path = "../${dep}" }`);
      }
      lines.push("");
    }
    const manifestToml = lines.join("\n");
    try {
      const _parsed = readManifest(manifestToml, `/workspace/packages/${pkg.name}`);
    } catch (e) {
      errors.push(
        `generated manifest for '${pkgFullName}' failed validation: ${(e as { message: string }).message}`,
      );
    }
    members.push({
      packageName: pkgFullName,
      path: `packages/${pkg.name}`,
      manifestToml,
      dependsOn: pkg.dependsOn.map((d) => `fishc-${d}`),
      fileCount: pkg.files.length,
    });
  }

  return {
    ok: errors.length === 0,
    rootManifestToml,
    members,
    errors,
  };
}

// --- Package fingerprint cache serialization ---

export function serializePackageCache(
  entries: Ref<PackageCacheEntry[]>,
): string {
  let parts: string[] = [];
  for (const e of entries) {
    parts.push(
      `{"name":${JSON.stringify(e.name)},"sourceHash":${JSON.stringify(e.sourceHash)},"interfaceHash":${JSON.stringify(e.interfaceHash)},"fileCount":${e.fileCount},"abiFingerprint":${JSON.stringify(e.abiFingerprint)},"libraryPath":${JSON.stringify(e.libraryPath)},"manifestPath":${JSON.stringify(e.manifestPath)}}`,
    );
  }
  return `{"schemaVersion":1,"packages":[${parts.join(",")}]}\n`;
}

type RawCacheDoc = {
  schemaVersion?: i64;
  packages?: PackageCacheEntry[];
};

export function parsePackageCache(text: string): PackageCacheEntry[] {
  try {
    const doc = JSON.parse<RawCacheDoc>(text);
    if (doc.packages === undefined) return [];
    return [...doc.packages!];
  } catch (_e) {
    return [];
  }
}

// --- Text and JSON formatters ---

export function formatCompilerPackageGraphText(
  report: Ref<CompilerPackageGraphReport>,
): string[] {
  let lines: string[] = [];
  lines.push(
    `compiler package graph: ${report.assignedFiles}/${report.totalFiles} files in ${report.packages.length} packages`,
  );
  for (const pkg of report.packages) {
    const deps =
      pkg.dependsOn.length === 0 ? "none" : pkg.dependsOn.join(", ");
    lines.push(
      `  ${pkg.name} (${pkg.files.length} files, internal=${pkg.internalEdges}, outgoing=${pkg.outgoingEdges}) -> [${deps}]`,
    );
  }
  if (report.violations.length === 0 && report.unassignedFiles.length === 0) {
    lines.push(
      `status: ok (acyclic, 0 upward violations, ${report.crossEdges.length} downward cross-package imports)`,
    );
  } else {
    lines.push(
      `status: FAILED (${report.violations.length} upward violations, ${report.unassignedFiles.length} unassigned files)`,
    );
    for (const v of report.violations) {
      lines.push(
        `  violation: ${v.fromPackage}/${v.fromFile} -> ${v.toPackage}/${v.toFile}`,
      );
    }
  }
  return lines;
}

export function formatCompilerPackageGraphJson(
  report: Ref<CompilerPackageGraphReport>,
): string {
  let pkgParts: string[] = [];
  for (const pkg of report.packages) {
    const depsJson = pkg.dependsOn.map((d) => JSON.stringify(d)).join(",");
    const filesJson = pkg.files.map((f) => JSON.stringify(f)).join(",");
    pkgParts.push(
      `{"name":${JSON.stringify(pkg.name)},"dependsOn":[${depsJson}],"fileCount":${pkg.files.length},"internalEdges":${pkg.internalEdges},"outgoingEdges":${pkg.outgoingEdges},"files":[${filesJson}]}`,
    );
  }
  let violParts: string[] = [];
  for (const v of report.violations) {
    violParts.push(
      `{"fromFile":${JSON.stringify(v.fromFile)},"fromPackage":${JSON.stringify(v.fromPackage)},"toFile":${JSON.stringify(v.toFile)},"toPackage":${JSON.stringify(v.toPackage)}}`,
    );
  }
  return `{"srcDir":${JSON.stringify(report.srcDir)},"totalFiles":${report.totalFiles},"assignedFiles":${report.assignedFiles},"acyclic":${report.acyclic ? "true" : "false"},"crossEdgeCount":${report.crossEdges.length},"packages":[${pkgParts.join(",")}],"violations":[${violParts.join(",")}]}`;
}

export function formatRebuildPlanText(plan: Ref<RebuildPlan>): string[] {
  let lines: string[] = [];
  if (!plan.ok) {
    lines.push(`rebuild plan: FAILED (cycle: ${plan.cycle.join(", ")})`);
    return lines;
  }
  lines.push(
    `rebuild plan: ${plan.toRebuild.length} rebuild, ${plan.skipped.length} cached (order: ${plan.order.join(" -> ")})`,
  );
  for (const d of plan.decisions) {
    const trig =
      d.triggeredBy.length > 0 ? ` (by ${d.triggeredBy.join(", ")})` : "";
    lines.push(
      `  ${d.name}: ${d.rebuild ? "REBUILD" : "SKIP"} [${d.reason}]${trig}`,
    );
  }
  return lines;
}

export function formatRebuildPlanJson(plan: Ref<RebuildPlan>): string {
  let decParts: string[] = [];
  for (const d of plan.decisions) {
    const trigJson = d.triggeredBy.map((t) => JSON.stringify(t)).join(",");
    decParts.push(
      `{"name":${JSON.stringify(d.name)},"rebuild":${d.rebuild ? "true" : "false"},"reason":${JSON.stringify(d.reason)},"interfaceChanged":${d.interfaceChanged ? "true" : "false"},"triggeredBy":[${trigJson}]}`,
    );
  }
  const orderJson = plan.order.map((o) => JSON.stringify(o)).join(",");
  const rebuildJson = plan.toRebuild.map((r) => JSON.stringify(r)).join(",");
  const skippedJson = plan.skipped.map((s) => JSON.stringify(s)).join(",");
  const cycleJson = plan.cycle.map((c) => JSON.stringify(c)).join(",");
  return `{"ok":${plan.ok ? "true" : "false"},"order":[${orderJson}],"toRebuild":[${rebuildJson}],"skipped":[${skippedJson}],"cycle":[${cycleJson}],"decisions":[${decParts.join(",")}]}`;
}
