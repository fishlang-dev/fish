// Quick fix generating missing class members for an unsatisfied `implements` interface.
import type { ClassId } from "./arenas.fsh";
import {
  shown,
  written,
  type CompileError,
  type ImplementStub,
  type Names,
} from "./diag.fsh";
import { missingMembers, type Members } from "./interfaces.fsh";
import type { Interface, Param } from "./parser.fsh";
import type {
  ClassType,
  Field,
  InterfaceType,
  Method,
  Type,
  Typing,
} from "./typing.fsh";

type AstMethodInfo = {
  hasThis: boolean;
  paramNames: string[];
  paramOptional: boolean[];
};

function isThisParam(p: Ref<Param>): boolean {
  return p.pattern.kind === "ident" && p.pattern.name === "this";
}

function collectInterfaceAst(
  decls: Ref<Map<string, Interface>>,
  name: string,
  seen: Mut<Set<string>>,
  getters: Mut<Set<string>>,
  methods: Mut<Map<string, AstMethodInfo>>,
  statics: Mut<Map<string, AstMethodInfo>>,
): void {
  if (seen.has(name)) return;
  seen.add(name);
  const face = decls.get(name);
  if (face === undefined) return;
  for (const ext of face!.extends) {
    if (ext.kind === "ref")
      collectInterfaceAst(decls, ext.name, seen, getters, methods, statics);
  }
  for (const m of face!.members) {
    if (m.kind === "get" && typeof m.name === "string") {
      getters.add(m.name);
      continue;
    }
    if (m.kind !== "method" || typeof m.name !== "string") continue;
    const hasThis = m.params.length > 0 && isThisParam(m.params[0]!);
    const start: usize = hasThis ? 1 : 0;
    let paramNames: string[] = [];
    let paramOptional: boolean[] = [];
    for (let i = start; i < m.params.length; i++) {
      const p: Ref<Param> = m.params[i]!;
      paramNames.push(p.pattern.kind === "ident" ? p.pattern.name : "");
      paramOptional.push(p.optional);
    }
    const info: AstMethodInfo = { hasThis, paramNames, paramOptional };
    if (m.static === true) statics.set(m.name, info);
    else methods.set(m.name, info);
  }
}

function memberKey(name: string): string {
  if (name.startsWith("[") || /^[A-Za-z_$][\w$]*$/.test(name)) return name;
  return JSON.stringify(name);
}

// Formats a type with `null` removed when written on an optional `name?: T` parameter.
function showOptionalParamType(typing: Ref<Typing>, t: Type): string {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  if (r?.kind !== "union") return typing.show(t);
  let rest: Type[] = [];
  for (const m of r.members) if (m !== "null") rest.push(m);
  if (rest.length === 0) return typing.show(t);
  if (rest.length === 1) return typing.show(rest[0]!);
  return rest.map((m) => typing.show(m)).join(" | ");
}

function formatMethod(
  typing: Ref<Typing>,
  m: Ref<Method>,
  ast: Ref<AstMethodInfo | undefined>,
  isStatic: boolean,
): string {
  const isAsync =
    typing.promiseElement(m.returns) !== undefined ||
    typing.kindOf(m.returns) === "future";
  let prefix = "";
  if (isStatic) prefix += "static ";
  if (isAsync) prefix += "async ";

  let typeParams = "";
  if (m.generic !== undefined && m.generic!.names.length > 0) {
    let parts: string[] = [];
    for (let i: usize = 0; i < m.generic!.names.length; i++) {
      const name = m.generic!.names[i]!;
      const placeholder = m.generic!.own[i]!;
      const rec =
        typeof placeholder === "string" ? undefined : typing.rec(placeholder);
      if (rec?.kind === "param" && rec.bound !== undefined)
        parts.push(`${name} extends ${typing.show(rec.bound!)}`);
      else parts.push(name);
    }
    typeParams = `<${parts.join(", ")}>`;
  }

  let params: string[] = [];
  if (!isStatic) {
    if (m.mutable === true) params.push("this: Mut<this>");
    else if (m.owned === true) params.push("this: Own<this>");
    else if (ast !== undefined && ast!.hasThis) params.push("this: Ref<this>");
  }
  for (let i: usize = 0; i < m.params.length; i++) {
    const isRest = m.rest === true && i + 1 === m.params.length;
    const isOpt =
      !isRest &&
      ((ast !== undefined &&
        i < ast!.paramOptional.length &&
        ast!.paramOptional[i] === true) ||
        (m.optional !== undefined &&
          i < m.optional!.length &&
          m.optional![i] === true) ||
        (m.least !== undefined && i >= m.least!));
    const astName =
      ast !== undefined && i < ast!.paramNames.length
        ? ast!.paramNames[i]!
        : "";
    const pName = astName !== "" ? astName : `arg${i}`;
    const pType = isOpt
      ? showOptionalParamType(typing, m.params[i]!)
      : typing.show(m.params[i]!);
    params.push(
      `${isRest ? "..." : ""}${pName}${isOpt ? "?" : ""}: ${pType}`,
    );
  }

  const ret = typing.show(m.returns);
  const throwsClause =
    m.throws !== undefined ? ` throws ${typing.show(m.throws!)}` : "";
  return `${prefix}${memberKey(m.name)}${typeParams}(${params.join(", ")}): ${ret}${throwsClause} {\n  todo();\n}`;
}

// Builds the unindented member stubs for a class that fails to satisfy `trait`, or undefined when
// no missing members can be added.
/** @throws {CompileError} */
export function buildImplementStub(
  classId: ClassId,
  type: ClassType,
  trait: InterfaceType,
  members: Mut<Members>,
  decls: Ref<Map<string, Interface>>,
): ImplementStub | undefined {
  const missing = missingMembers(type, trait, members);
  if (
    missing.fields.length === 0 &&
    missing.methods.length === 0 &&
    missing.statics.length === 0
  )
    return undefined;

  const typing = members.typingView();
  const wanted = typing.rec(trait);
  const baseName =
    wanted.generic !== undefined ? wanted.generic!.name : wanted.name;

  let seen = new Set<string>();
  let getters = new Set<string>();
  let astMethods = new Map<string, AstMethodInfo>();
  let astStatics = new Map<string, AstMethodInfo>();
  collectInterfaceAst(decls, baseName, seen, getters, astMethods, astStatics);

  let out: string[] = [];
  for (const mf of missing.fields) {
    const f: Ref<Field> = mf.field;
    const tStr = typing.show(f.type);
    if (getters.has(f.name) || mf.hasSetter) {
      out.push(`get ${memberKey(f.name)}(): ${tStr} {\n  todo();\n}`);
    } else {
      const ro = f.readonly === true ? "readonly " : "";
      out.push(`${ro}${memberKey(f.name)}: ${tStr} = todo();`);
    }
  }
  for (const m of missing.methods) {
    const ast = astMethods.get(m.name);
    out.push(formatMethod(typing, m, ast, false));
  }
  for (const m of missing.statics) {
    const ast = astStatics.get(m.name);
    out.push(formatMethod(typing, m, ast, true));
  }
  if (out.length === 0) return undefined;

  const traitName = typing.show(trait);
  const classNode = members.arenas().classNodeOf(classId);
  return {
    trait: traitName,
    classStart: classNode.start,
    classEnd: classNode.end,
    members: out,
  };
}

function lineIndent(text: string, offset: usize): string {
  const prevNl = text.lastIndexOf("\n", offset as i64);
  const lineStart: usize = prevNl < 0 ? 0 : ((prevNl as usize) + 1);
  let i = lineStart;
  while (
    i < text.length &&
    (text.charAt(i as i64) === " " || text.charAt(i as i64) === "\t")
  )
    i++;
  return text.slice(lineStart as i64, i as i64);
}

// Detects the indentation unit used in `text` (or inside the class body), falling back to two spaces.
function detectIndent(
  text: string,
  classStart: usize,
  closePos: usize,
  baseIndent: string,
): { memberIndent: string; unit: string } {
  // First look for an existing indented line inside the class body.
  const openPos = text.indexOf("{", classStart as i64);
  if (openPos >= 0 && (openPos as usize) < closePos) {
    let pos = (openPos as usize) + 1;
    while (pos < closePos) {
      const nl = text.indexOf("\n", pos as i64);
      if (nl < 0 || (nl as usize) >= closePos) break;
      const lineStart = (nl as usize) + 1;
      let i = lineStart;
      while (
        i < closePos &&
        (text.charAt(i as i64) === " " || text.charAt(i as i64) === "\t")
      )
        i++;
      if (
        i < closePos &&
        text.charAt(i as i64) !== "\n" &&
        text.charAt(i as i64) !== "\r"
      ) {
        const ind = text.slice(lineStart as i64, i as i64);
        if (ind.length > baseIndent.length && ind.startsWith(baseIndent))
          return { memberIndent: ind, unit: ind.slice(baseIndent.length as i64) };
      }
      pos = lineStart;
    }
  }
  // Otherwise inspect the file for tabs vs 4 spaces vs 2 spaces.
  let pos: usize = 0;
  while (pos < text.length) {
    const nl = text.indexOf("\n", pos as i64);
    if (nl < 0) break;
    const lineStart = (nl as usize) + 1;
    if (lineStart >= text.length) break;
    const ch = text.charAt(lineStart as i64);
    if (ch === "\t") return { memberIndent: baseIndent + "\t", unit: "\t" };
    if (ch === " ") {
      let i = lineStart;
      while (i < text.length && text.charAt(i as i64) === " ") i++;
      const count = i - lineStart;
      if (
        count >= 2 &&
        i < text.length &&
        text.charAt(i as i64) !== "\n" &&
        text.charAt(i as i64) !== "\r"
      ) {
        const unit = count >= 4 ? "    " : "  ";
        return { memberIndent: baseIndent + unit, unit };
      }
    }
    pos = lineStart;
  }
  return { memberIndent: baseIndent + "  ", unit: "  " };
}

function isSpace(ch: string): boolean {
  return ch === " " || ch === "\t" || ch === "\r" || ch === "\n";
}

// Formats the edit inserting `stub.members` before the closing `}` of the class in `text`.
export function implementEdit(
  text: string,
  classStart: usize,
  classEnd: usize,
  stub: Ref<ImplementStub>,
  names: Ref<Names>,
): { title: string; start: usize; end: usize; text: string } | undefined {
  if (stub.members.length === 0 || classEnd === 0 || classEnd > text.length)
    return undefined;
  let closePos = classEnd - 1;
  while (closePos > classStart && text.charAt(closePos as i64) !== "}")
    closePos--;
  if (text.charAt(closePos as i64) !== "}") return undefined;

  let prev = closePos;
  while (prev > classStart && isSpace(text.charAt((prev - 1) as i64))) prev--;
  const insertAt = prev;

  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const baseIndent = lineIndent(text, classStart);
  const { memberIndent, unit } = detectIndent(
    text,
    classStart,
    closePos,
    baseIndent,
  );

  let lines: string[] = [];
  for (const raw of stub.members) {
    const clean = shown(written(raw, names), names);
    for (const line of clean.split("\n")) {
      if (line.startsWith("  "))
        lines.push(memberIndent + unit + line.slice(2));
      else lines.push(memberIndent + line);
    }
  }
  const traitName = shown(written(stub.trait, names), names);
  return {
    title: `Implement missing members of ${traitName}`,
    start: insertAt,
    end: closePos,
    text: eol + lines.join(eol) + eol + baseIndent,
  };
}
