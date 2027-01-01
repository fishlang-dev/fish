import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import type { Checked } from "./check.fsh";
import { sourceOf } from "./diag.fsh";
import {
  itemName,
  namesIn,
  pointerSymbol,
  quoted,
  symbolIn,
  symbolNames,
} from "./emit.fsh";
import type { Loaded, Module } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import { STD_BASE } from "./std.fsh";
import { bodyOf, type Arenas, type InstanceId } from "./arenas.fsh";
import type { Typing } from "./typing.fsh";

// Strips leading `@` and surrounding quotes from an LLVM symbol name.
export function unquoteLlvmSymbol(sym: string): string {
  const s = sym.startsWith("@") ? sym.slice(1) : sym;
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"'))
    return s.slice(1, -1);
  return s;
}

// The mutable global slot holding the active function pointer for `llvmSym`.
export function hotPatchSlotName(llvmSym: string): string {
  return `@"fsh.hot.${quoted(unquoteLlvmSymbol(llvmSym))}"`;
}

// Deterministic, C-identifier-safe symbol name exported by a patch shared library for `dlsym`.
export function hotPatchExportName(llvmSym: string): string {
  const raw = unquoteLlvmSymbol(llvmSym);
  let out = "fsh_hp_";
  for (let i: usize = 0; i < raw.length; i++) {
    const ch = raw.charCodeAt(i);
    const isAlnum =
      (ch >= 48 && ch <= 57) ||
      (ch >= 65 && ch <= 90) ||
      (ch >= 97 && ch <= 122);
    if (isAlnum) out += raw.slice(i as i64, (i + 1) as i64);
    else out += `_${ch.toString(16)}_`;
  }
  return out;
}

export type HotPatchFunctionInfo = {
  symbol: string;
  name: string;
  signature: string;
  patchable: boolean;
  bodyHash: string;
};

export type HotPatchSnapshot = {
  types: Map<string, string>;
  globals: Map<string, string>;
  functions: Map<string, HotPatchFunctionInfo>;
  exports: Set<string>;
};

export type HotPatchDecision =
  | { kind: "noop" }
  | { kind: "patch"; symbols: string[]; names: string[] }
  | { kind: "restart"; reason: string };

function sha256(text: string): string {
  return createHash("sha256").update(text).digest("hex");
}

// Extracts the LLVM `define` header lines keyed by symbol name, with linkage and trailing
// attribute group numbers normalized away so only ABI signature differences show up.
function extractDefineHeaders(ir: Ref<string[]>): Map<string, string> {
  let headers = new Map<string, string>();
  for (const piece of ir) {
    let start: i64 = 0;
    while (start < (piece.length as i64)) {
      let end = piece.indexOf("\n", start);
      if (end < 0) end = piece.length as i64;
      const line = piece.slice(start, end);
      start = end + 1;
      if (!line.startsWith("define ")) continue;
      const name = itemName(line);
      if (name === undefined) continue;
      // Strip linkage prefix and trailing `#N {` / `personality ...` attrs for ABI comparison.
      let norm = line
        .replace(/^define (?:internal |private |weak |external )?/, "define ")
        .replace(/ #\d+/g, "")
        .replace(/ noinline/g, "")
        .replace(/ alwaysinline/g, "")
        .replace(/ cold/g, "")
        .trim();
      headers.set(name, norm);
    }
  }
  return headers;
}

// Extracts all `%Name = type ...` lines from the IR.
function extractIrTypes(ir: Ref<string[]>): Map<string, string> {
  let out = new Map<string, string>();
  for (const piece of ir) {
    let start: i64 = 0;
    while (start < (piece.length as i64)) {
      let end = piece.indexOf("\n", start);
      if (end < 0) end = piece.length as i64;
      const line = piece.slice(start, end);
      start = end + 1;
      if (!line.startsWith("%")) continue;
      const eq = line.indexOf(" = type ");
      if (eq < 0) continue;
      out.set(line.slice(0, eq), line.slice(eq + 8).trim());
    }
  }
  return out;
}

function isUserModule(m: Ref<Module>, entryPkg: string | undefined): boolean {
  return (
    m.pkg === entryPkg &&
    !m.path.startsWith("std:") &&
    !m.path.startsWith("pkg:") &&
    !m.path.startsWith("rust:") &&
    m.owner === undefined
  );
}

// Extracts user-declared type, interface, enum, class layout, and top-level state fingerprints
// from the loaded AST modules.
function collectModuleDeclarations(
  loaded: Ref<Loaded>,
  types: Mut<Map<string, string>>,
  globals: Mut<Map<string, string>>,
): void {
  if (loaded.modules.length === 0) return;
  const entryPkg = loaded.modules[0]!.pkg;
  for (const m of loaded.modules) {
    if (!isUserModule(m, entryPkg)) continue;
    const base = m.base;
    const sliceOf = (start: usize, end: usize): string => {
      const a = start >= base ? ((start - base) as i64) : 0;
      const b = end >= base ? ((end - base) as i64) : a;
      return m.src.slice(a, b).trim();
    };
    for (const stmt of m.statements) {
      const inner: Ref<Stmt> = stmt.kind === "export" ? stmt.body : stmt;
      if (inner.kind === "typeAlias") {
        types.set(
          `type:${m.path}:${inner.name}`,
          sha256(sliceOf(inner.start, inner.end)),
        );
      } else if (inner.kind === "interface") {
        types.set(
          `interface:${m.path}:${inner.name}`,
          sha256(sliceOf(inner.start, inner.end)),
        );
      } else if (inner.kind === "enum") {
        types.set(
          `enum:${m.path}:${inner.name}`,
          sha256(sliceOf(inner.start, inner.end)),
        );
      } else if (inner.kind === "class") {
        // Capture class header + all non-method fields/properties so field layout changes
        // trigger a restart while method body edits remain patchable.
        const clsName = inner.name ?? `${inner.start}`;
        const extText =
          inner.extends !== undefined
            ? sliceOf(inner.extends!.start, inner.extends!.end)
            : "";
        let parts: string[] = [`class ${clsName}`, extText];
        for (const mem of inner.members) {
          if (mem.kind === "field") {
            parts.push(`field:${sliceOf(mem.start, mem.end)}`);
          } else if (mem.kind === "method") {
            // Capture method signature without body.
            const sigEnd =
              mem.body !== undefined && mem.body.length > 0
                ? mem.body[0]!.start
                : mem.end;
            const mName =
              typeof mem.name === "string"
                ? mem.name
                : sliceOf(mem.name.start, mem.name.end);
            parts.push(`method:${mName}:${sliceOf(mem.start, sigEnd)}`);
          }
        }
        types.set(`class:${m.path}:${clsName}`, sha256(parts.join("\n")));
      } else if (inner.kind === "let") {
        for (const decl of inner.declarations) {
          const targetName = sliceOf(decl.target.start, decl.target.end);
          const key = `top:${m.path}:${targetName}`;
          globals.set(key, sha256(sliceOf(decl.start, decl.end)));
        }
      }
    }
  }
}

// Captures a snapshot of a checked + emitted program for hot-patch classification.
export function snapshotProgram(
  checked: Ref<Checked>,
  loaded: Ref<Loaded>,
  ir: Ref<string[]>,
): HotPatchSnapshot {
  let types = extractIrTypes(ir);
  let globals = new Map<string, string>();
  let functions = new Map<string, HotPatchFunctionInfo>();
  let exports = new Set<string>();

  collectModuleDeclarations(loaded, types, globals);

  const arenas: Ref<Arenas> = checked.tables.arenas;
  const typing: Ref<Typing> = checked.tables.typing;
  const names = symbolNames(arenas, typing);
  const defineHeaders = extractDefineHeaders(ir);
  const entrySrc = loaded.modules.length > 0 ? loaded.modules[0]!.src : "";
  const entryFile = loaded.modules.length > 0 ? loaded.modules[0]!.path : "";

  for (const mv of checked.tables.moduleValues) {
    exports.add(mv.name);
  }

  // Record every thread-local global.
  for (const [tlName, info] of checked.tables.threadLocals) {
    const ty = info.type !== undefined ? typing.keyOf(info.type!) : "unknown";
    globals.set(`tls:${tlName}`, `tls:${ty}:${info.exported ? "exp" : "int"}`);
  }

  // Record every concrete non-retired user instance.
  for (const id of checked.instances) {
    const inst = arenas.instanceOf(id);
    if (inst.retired === true || !inst.concrete) continue;
    const body = bodyOf(arenas, inst);
    if (body.start >= STD_BASE) continue;

    // Top-level consts, comptime blocks, and @init functions are top-level state.
    if (body.comptime !== undefined || body.init === true) {
      const srcInfo = sourceOf(entrySrc, entryFile, body.start, loaded.sources);
      const endInfo = sourceOf(entrySrc, entryFile, body.end, loaded.sources);
      const text =
        srcInfo.file === endInfo.file && endInfo.offset >= srcInfo.offset
          ? srcInfo.src.slice(srcInfo.offset as i64, endInfo.offset as i64)
          : "";
      const key =
        body.init === true ? `init:${body.name}` : `const:${body.name}`;
      globals.set(
        key,
        `${typing.keyOf(inst.returns)}:${sha256(text)}`,
      );
      continue;
    }

    const baseSym = symbolIn(arenas, inst, names);
    const ptrSym = pointerSymbol(baseSym);
    const actualSym = defineHeaders.has(ptrSym) ? ptrSym : baseSym;
    const header = defineHeaders.get(actualSym) ?? "";

    // Build semantic + ABI signature string.
    let paramKeys: string[] = [];
    if (inst.signature !== undefined) {
      for (const p of inst.signature!) paramKeys.push(typing.keyOf(p));
    }
    const retKey = typing.keyOf(inst.returns);
    const throwsKey =
      inst.throws !== undefined ? typing.keyOf(inst.throws!) : "";
    const sig = [
      `params(${paramKeys.join(",")})`,
      `ret(${retKey})`,
      `throws(${throwsKey})`,
      `async(${body.async === true ? "1" : "0"})`,
      `gen(${body.generator === true ? "1" : "0"})`,
      `foreign(${body.foreign === true ? "1" : "0"})`,
      `exported(${body.exported === true ? "1" : "0"})`,
      `weak(${body.weak === true ? "1" : "0"})`,
      `ir(${header})`,
    ].join("|");

    const patchable =
      body.name !== "main" &&
      body.start < STD_BASE &&
      body.foreign !== true &&
      body.rust === undefined &&
      body.probe !== true &&
      body.closure === undefined &&
      inst.future === undefined &&
      inst.generator === undefined;

    const srcInfo = sourceOf(entrySrc, entryFile, body.start, loaded.sources);
    const endInfo = sourceOf(entrySrc, entryFile, body.end, loaded.sources);
    const bodyText =
      srcInfo.file === endInfo.file && endInfo.offset >= srcInfo.offset
        ? srcInfo.src.slice(srcInfo.offset as i64, endInfo.offset as i64)
        : header;

    const displayName =
      body.self !== undefined && body.owner !== undefined
        ? `${body.owner}.${body.name}`
        : body.name;

    if (body.exported === true) exports.add(`fn:${displayName}`);

    functions.set(actualSym, {
      symbol: actualSym,
      name: displayName,
      signature: sig,
      patchable,
      bodyHash: sha256(bodyText),
    });
  }

  return { types, globals, functions, exports };
}

// Classifies the difference between two compiled snapshots as noop, patch, or restart.
export function classifyHotPatch(
  before: Ref<HotPatchSnapshot>,
  after: Ref<HotPatchSnapshot>,
): HotPatchDecision {
  // 1. Check types / struct / class / enum layouts.
  for (const [name, oldLayout] of before.types) {
    const newLayout = after.types.get(name);
    if (newLayout === undefined)
      return { kind: "restart", reason: `type layout changed (${name} removed)` };
    if (newLayout !== oldLayout)
      return { kind: "restart", reason: `type layout changed (${name})` };
  }
  for (const [name] of after.types) {
    if (!before.types.has(name))
      return { kind: "restart", reason: `type layout changed (${name} added)` };
  }

  // 2. Check top-level state (consts, globals, thread-locals, @init).
  for (const [name, oldVal] of before.globals) {
    const newVal = after.globals.get(name);
    if (newVal === undefined)
      return { kind: "restart", reason: `top-level state removed (${name})` };
    if (newVal !== oldVal)
      return { kind: "restart", reason: `top-level state changed (${name})` };
  }
  for (const [name] of after.globals) {
    if (!before.globals.has(name))
      return { kind: "restart", reason: `new top-level state added (${name})` };
  }

  // 3. Check exports.
  if (before.exports.size !== after.exports.size)
    return { kind: "restart", reason: "exports changed" };
  for (const exp of before.exports) {
    if (!after.exports.has(exp))
      return { kind: "restart", reason: `export removed (${exp})` };
  }

  // 4. Check functions: added, removed, signature changed, or body changed.
  for (const [sym, oldFn] of before.functions) {
    if (!after.functions.has(sym))
      return { kind: "restart", reason: `function ${oldFn.name} removed` };
  }
  let changedSymbols: string[] = [];
  let changedNames: string[] = [];
  for (const [sym, newFn] of after.functions) {
    const oldFn = before.functions.get(sym);
    if (oldFn === undefined)
      return { kind: "restart", reason: `new function ${newFn.name} added` };
    if (oldFn.signature !== newFn.signature)
      return {
        kind: "restart",
        reason: `signature of ${newFn.name} changed`,
      };
    if (oldFn.bodyHash !== newFn.bodyHash) {
      if (!newFn.patchable)
        return {
          kind: "restart",
          reason: `non-patchable function ${newFn.name} changed`,
        };
      changedSymbols.push(sym);
      if (!changedNames.includes(newFn.name)) changedNames.push(newFn.name);
    }
  }

  if (changedSymbols.length === 0) return { kind: "noop" };
  return { kind: "patch", symbols: changedSymbols, names: changedNames };
}

// Extracts the LLVM type token immediately following `global ` in a global definition line.
function llvmGlobalType(afterGlobal: string): string {
  const s = afterGlobal.trimStart();
  if (s.length === 0) return "ptr";
  const first = s.charCodeAt(0);
  if (first === 123 || first === 91 || first === 60) {
    // `{ ... }`, `[ ... ]`, `< ... >`
    let depth: i64 = 0;
    let inQuotes = false;
    for (let i: usize = 0; i < s.length; i++) {
      const ch = s.charCodeAt(i);
      if (ch === 34) inQuotes = !inQuotes;
      if (inQuotes) continue;
      if (ch === 123 || ch === 91 || ch === 60) depth++;
      else if (ch === 125 || ch === 93 || ch === 62) {
        depth--;
        if (depth === 0) return s.slice(0, (i + 1) as i64);
      }
    }
    return s;
  }
  if (first === 37 && s.length > 1 && s.charCodeAt(1) === 34) {
    // `%"quoted.type"`
    const close = s.indexOf('"', 2);
    return close >= 0 ? s.slice(0, close + 1) : s;
  }
  const sp = s.indexOf(" ");
  return sp >= 0 ? s.slice(0, sp) : s;
}

// Whether a global definition line defines a mutable/external host global that a patch library
// must import as `external global` rather than duplicate.
function isExternalHostGlobal(name: string, line: string): boolean {
  if (name.startsWith('@"fsh.hot.')) return true;
  if (line.includes("= external ")) return true;
  if (line.includes("= global ")) return true;
  if (line.includes("= thread_local global ")) return true;
  if (line.includes("= weak global ")) return true;
  if (line.includes("= common global ")) return true;
  return false;
}

// Converts a mutable global definition into an `external` declaration referencing the host binary.
function toExternalGlobalDecl(name: string, line: string): string {
  if (line.includes("= external ")) return line;
  const isTls = line.includes("thread_local ");
  const marker = "global ";
  const at = line.indexOf(marker);
  if (at < 0) return `${name} = external global ptr`;
  const ty = llvmGlobalType(line.slice(at + (marker.length as i64)));
  return isTls
    ? `${name} = external thread_local global ${ty}`
    : `${name} = external global ${ty}`;
}

// Rewrites a `define` block to export it under `@<hotPatchExportName(sym)>` with external linkage.
function rewritePatchDefine(sym: string, block: string): string {
  const nl = block.indexOf("\n");
  const head = nl >= 0 ? block.slice(0, nl) : block;
  const rest = nl >= 0 ? block.slice(nl) : "";
  const exportSym = `@${hotPatchExportName(sym)}`;
  const externalHead = head
    .replace(/^define (?:internal |private |weak )?/, "define ")
    .replace(sym, exportSym);
  return externalHead + rest;
}

// Builds a minimal, self-contained LLVM IR module containing only `changedSymbols` and their
// transitively needed helper definitions, private constants, external host globals, and declares.
export function buildPatchIr(
  fullIr: Ref<string[]>,
  changedSymbols: Ref<string[]>,
): string | undefined {
  let header: string[] = [];
  let attributes: string[] = [];
  let defines = new Map<string, string>();
  let globals = new Map<string, string>();
  let declares = new Map<string, string>();

  // Parse the full IR into top-level sections.
  let inDefine = false;
  let defineSym = "";
  let defineLines: string[] = [];

  for (const piece of fullIr) {
    let start: i64 = 0;
    while (start < (piece.length as i64)) {
      let end = piece.indexOf("\n", start);
      if (end < 0) end = piece.length as i64;
      const line = piece.slice(start, end);
      start = end + 1;

      if (inDefine) {
        defineLines.push(line);
        if (line === "}") {
          defines.set(defineSym, defineLines.join("\n"));
          inDefine = false;
          defineSym = "";
          defineLines = [];
        }
        continue;
      }

      if (
        line.startsWith("source_filename ") ||
        line.startsWith("target datalayout ") ||
        line.startsWith("target triple ") ||
        (line.startsWith("%") && line.includes(" = type "))
      ) {
        header.push(line);
      } else if (line.startsWith("attributes #")) {
        attributes.push(line);
      } else if (line.startsWith("define ")) {
        const name = itemName(line);
        if (name !== undefined) {
          inDefine = true;
          defineSym = name;
          defineLines = [line];
        }
      } else if (line.startsWith("declare ")) {
        const name = itemName(line);
        if (name !== undefined && !declares.has(name)) declares.set(name, line);
      } else if (line.startsWith("@")) {
        const name = itemName(line);
        if (name !== undefined && !globals.has(name)) globals.set(name, line);
      }
    }
  }

  for (const sym of changedSymbols) {
    if (!defines.has(sym)) return undefined;
  }

  let changedSet = new Set<string>([...changedSymbols]);
  let queue: string[] = [];
  let rewrittenDefines: string[] = [];

  for (const sym of changedSymbols) {
    const block = defines.get(sym)!;
    rewrittenDefines.push(rewritePatchDefine(sym, block));
    for (const ref of namesIn(block)) queue.push(ref);
  }

  let helperDefines = new Map<string, string>();
  let privateGlobals = new Map<string, string>();
  let externalGlobals = new Map<string, string>();
  let neededDeclares = new Map<string, string>();
  let visited = new Set<string>();

  let head: usize = 0;
  while (head < queue.length) {
    const ref = queue[head++]!;
    if (visited.has(ref) || changedSet.has(ref)) continue;
    visited.add(ref);

    const gLine = globals.get(ref);
    if (gLine !== undefined) {
      if (isExternalHostGlobal(ref, gLine)) {
        externalGlobals.set(ref, toExternalGlobalDecl(ref, gLine));
      } else {
        privateGlobals.set(ref, gLine);
        for (const sub of namesIn(gLine)) queue.push(sub);
      }
      continue;
    }

    const dLine = declares.get(ref);
    if (dLine !== undefined) {
      neededDeclares.set(ref, dLine);
      continue;
    }

    const fnBlock = defines.get(ref);
    if (fnBlock !== undefined) {
      helperDefines.set(ref, fnBlock);
      for (const sub of namesIn(fnBlock)) queue.push(sub);
    }
  }

  let out: string[] = [];
  for (const h of header) out.push(h);
  out.push("");
  for (const [, line] of externalGlobals) out.push(line);
  for (const [, line] of privateGlobals) out.push(line);
  out.push("");
  for (const [, line] of neededDeclares) out.push(line);
  out.push("");
  for (const [, block] of helperDefines) {
    out.push(block);
    out.push("");
  }
  for (const block of rewrittenDefines) {
    out.push(block);
    out.push("");
  }
  for (const attr of attributes) out.push(attr);
  out.push("");
  return out.join("\n");
}

// Compiles a patch IR module into a shared library (`.dylib` on macOS, `.so` on Linux).
/** @throws {Error} */
export function compilePatchLibrary(
  patchIr: string,
  outPath: string,
  cc = "clang",
): void {
  const darwin = process.platform === "darwin";
  const args = darwin
    ? [
        "-shared",
        "-fPIC",
        "-Wl,-undefined,dynamic_lookup",
        "-funwind-tables",
        "-x",
        "ir",
        "-",
        "-o",
        outPath,
      ]
    : [
        "-shared",
        "-fPIC",
        "-funwind-tables",
        "-x",
        "ir",
        "-",
        "-o",
        outPath,
      ];
  const res = spawnSync(cc, args, { input: patchIr });
  if (res.error !== null)
    throw new Error(`hotpatch clang failed to start: ${res.error!.message}`);
  if (res.status !== 0) {
    const stderr = new TextDecoder().decode(res.stderr);
    throw new Error(`hotpatch clang failed: ${stderr.trim()}`);
  }
}
