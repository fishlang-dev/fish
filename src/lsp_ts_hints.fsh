// Ownership hints on open TypeScript files: combines the syntactic ownership sketch with
// per-function Fish checker trials to determine parameter borrow/move modes, clone sites,
// and functions the Fish checker refuses.
import { realpathSync } from "std:fs";
import { basename, dirname, join, resolve } from "std:path";
import { CompileError, Lines, sourceOf } from "./diag.fsh";
import { fixBuffers } from "./fix.fsh";
import { findManifest } from "./manifest.fsh";
import { cachedSession } from "./mathlib.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type Param,
  type PropertyName,
  type Stmt,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { siblingFshPath, skeletonText } from "./port.fsh";
import { Queries } from "./queries.fsh";

export type TsPosition = { line: usize; character: usize };
export type TsRange = { start: TsPosition; end: TsPosition };
export type TsHint = {
  position: TsPosition;
  label: string;
  paddingLeft?: boolean;
  paddingRight?: boolean;
  tooltip?: string;
};
export type TsDiagnostic = {
  range: TsRange;
  severity: i64;
  code: string;
  source: string;
  message: string;
};

export type TsParamHint = {
  name: string;
  mode: string;
  reason: string;
  start: TsPosition;
  end: TsPosition;
};

export type TsCloneHint = {
  name: string;
  reason: string;
  start: TsPosition;
  end: TsPosition;
};

export type TsRefusal = {
  name: string;
  reason: string;
  start: TsPosition;
  end: TsPosition;
};

export type TsAnalysis = {
  paramHints: TsParamHint[];
  cloneHints: TsCloneHint[];
  refusals: TsRefusal[];
};

const MUTATORS = new Set([
  "push",
  "pop",
  "shift",
  "unshift",
  "splice",
  "sort",
  "reverse",
  "fill",
  "copyWithin",
  "set",
  "add",
  "delete",
  "clear",
]);
const KEEPERS = new Set(["push", "unshift", "splice", "set", "add"]);
const PRIMITIVES = new Set([
  "number",
  "string",
  "boolean",
  "bigint",
  "symbol",
  "null",
  "undefined",
  "void",
  "never",
  "i8",
  "i16",
  "i32",
  "i64",
  "u8",
  "u16",
  "u32",
  "u64",
  "f32",
  "f64",
  "isize",
  "usize",
]);
const CONSTANTS = new Set(["undefined", "NaN", "Infinity"]);

const TRIAL_MAX_STEPS: usize = 8;

type SketchedParam = {
  name: string;
  mode: string;
  reason: string;
  patternStart: usize;
  patternEnd: usize;
  hasType: boolean;
  typeText: string;
};

type TwiceSite = {
  name: string;
  start: usize;
  end: usize;
};

type FnRecord = {
  key: string;
  name: string;
  headerStart: usize;
  headerEnd: usize;
  bodyStart: usize;
  bodyEnd: usize;
  params: SketchedParam[];
  twice: TwiceSite[];
};

type BodyWalk = {
  names: Set<string>;
  changed: Map<string, [usize, string]>;
  stored: Map<string, [usize, string]>;
  stores: Map<string, usize>;
  twice: TwiceSite[];
  copies: Set<string>;
};

type TransHolder = {
  key: string;
  name: string;
  declStart: usize;
  declEnd: usize;
  bodyStart: usize;
  bodyEnd: usize;
  block: boolean;
  bodyText: string;
};

type CheckFailure = {
  offset: usize;
  code: string;
  message: string;
};

function posAt(lines: Mut<Lines>, src: string, offset: usize): TsPosition {
  const { line, col } = lines.locate("", src, Math.min(offset, src.length));
  return { line: line - 1, character: col - 1 };
}

function posBefore(a: Ref<TsPosition>, b: Ref<TsPosition>): boolean {
  return a.line < b.line || (a.line === b.line && a.character <= b.character);
}

function inRange(at: Ref<TsPosition>, range: Ref<TsRange>): boolean {
  return posBefore(range.start, at) && posBefore(at, range.end);
}

function primitiveType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref") return t.args.length === 0 && PRIMITIVES.has(t.name);
  if (t.kind === "literal") return true;
  if (t.kind === "union") return t.types.every(primitiveType);
  return false;
}

function primitiveValue(e: Ref<Expr>): boolean {
  return (
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "bigint" ||
    e.kind === "string" ||
    e.kind === "bool" ||
    e.kind === "template"
  );
}

function isCopied(
  type: Ref<TypeNode | undefined>,
  init: Ref<Expr | undefined>,
): boolean {
  if (type !== undefined) return primitiveType(type);
  return init !== undefined && primitiveValue(init);
}

function rootName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "this") return "this";
  if (e.kind === "member" || e.kind === "index") return rootName(e.object);
  if (e.kind === "nonNull") return rootName(e.expr);
  return undefined;
}

function markChanged(b: Mut<BodyWalk>, target: Ref<Expr>, at: usize, by: string) {
  const name = rootName(target);
  if (name !== undefined && b.names.has(name!) && !b.changed.has(name!))
    b.changed.set(name!, [at, by]);
}

function markStoredName(
  b: Mut<BodyWalk>,
  name: string,
  start: usize,
  end: usize,
  by: string,
  counted: boolean,
) {
  if (b.names.has(name) && !b.stored.has(name)) b.stored.set(name, [start, by]);
  if (!counted || b.copies.has(name) || CONSTANTS.has(name)) return;
  const n = (b.stores.get(name) ?? 0) + 1;
  b.stores.set(name, n);
  if (n === 2) b.twice.push({ name, start, end });
}

function markStored(
  b: Mut<BodyWalk>,
  v: Ref<Expr>,
  by: string,
  counted: boolean,
): void {
  if (v.kind === "ident")
    markStoredName(b, v.name, v.start, v.end, by, counted);
  else if (v.kind === "nonNull" || v.kind === "as" || v.kind === "satisfies")
    markStored(b, v.expr, by, counted);
}

function walkExprEvents(e: Ref<Expr>, b: Mut<BodyWalk>): void {
  if (e.kind === "assign") {
    const target: Ref<Expr> = e.target;
    if (target.kind === "member" || target.kind === "index") {
      markChanged(b, target, e.start, "assigns");
      if (e.op === "=") markStored(b, e.value, "stores", true);
    }
  } else if (e.kind === "update") {
    const operand: Ref<Expr> = e.operand;
    if (operand.kind === "member" || operand.kind === "index")
      markChanged(b, operand, e.start, "assigns");
  } else if (e.kind === "unary") {
    const operand: Ref<Expr> = e.operand;
    if (
      e.op === "delete" &&
      (operand.kind === "member" || operand.kind === "index")
    )
      markChanged(b, operand, e.start, "assigns");
  } else if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "member" && MUTATORS.has(callee.name)) {
      markChanged(b, callee.object, e.start, "calls");
      if (KEEPERS.has(callee.name))
        for (const a of e.args) markStored(b, a, "stores", true);
    }
  } else if (e.kind === "new") {
    const args: Ref<Expr[] | undefined> = e.args;
    if (args !== undefined) for (const a of args) markStored(b, a, "stores", true);
  } else if (e.kind === "array") {
    for (const el of e.elements)
      if (el !== undefined) markStored(b, el!, "stores", true);
  } else if (e.kind === "object") {
    for (const p of e.props) {
      if (p.kind === "property") markStored(b, p.value, "stores", true);
      else if (p.kind === "shorthand")
        markStoredName(b, p.name, p.start, p.end, "stores", true);
    }
  }
}

function walkBodyEvents(n: AnyNode, b: Mut<BodyWalk>): void {
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "function" || st.kind === "class") return;
    if (st.kind === "return" && st.value !== undefined)
      markStored(b, st.value!, "returns", false);
    if (st.kind === "let")
      for (const d of st.declarations)
        if (d.target.kind === "ident" && isCopied(d.type, d.init))
          b.copies.add(d.target.name);
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "class") return;
    walkExprEvents(e, b);
  } else if (n.of === "objectProp" && n.node.kind === "method") return;
  forEachChild(n, (c) => walkBodyEvents(c, b));
}

function modeReason(by: string): string {
  switch (by) {
    case "assigns":
      return "mutated by assignment";
    case "calls":
      return "mutated in place";
    case "stores":
      return "stored in body";
    case "returns":
      return "returned by value";
    case "keeps":
      return "kept as a field";
    default:
      return "only read";
  }
}

function sigEnd(
  start: usize,
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
): usize {
  let at = start;
  for (const t of typeParams) if (t.end > at) at = t.end;
  for (const p of params) if (p.end > at) at = p.end;
  if (returnType !== undefined && returnType.end > at) at = returnType.end;
  return at;
}

function propKeyName(k: Ref<PropertyName>): string {
  return typeof k === "string" ? k : "[computed]";
}

function headerSpanOf(
  src: string,
  declStart: usize,
  searchEnd: usize,
  name: string,
): [usize, usize] {
  const shortName = name.includes(".")
    ? name.slice((name.lastIndexOf(".") + 1) as i64)
    : name;
  const cleanName = shortName.startsWith("get ")
    ? shortName.slice(4)
    : shortName.startsWith("set ")
      ? shortName.slice(4)
      : shortName;
  if (cleanName !== "" && cleanName !== "default" && cleanName !== "[computed]") {
    const idx = src.indexOf(cleanName, declStart as i64);
    if (idx >= 0 && (idx as usize) < searchEnd)
      return [idx as usize, (idx as usize) + cleanName.length];
  }
  const lineEnd = src.indexOf("\n", declStart as i64);
  const end =
    lineEnd >= 0 && (lineEnd as usize) < searchEnd
      ? (lineEnd as usize)
      : searchEnd;
  return [declStart, end];
}

function sketchFunction(
  src: string,
  counts: Mut<Map<string, usize>>,
  name: string,
  declStart: usize,
  bodyStart: usize,
  bodyEnd: usize,
  params: Ref<Param[]>,
  body: AnyNode,
  out: Mut<FnRecord[]>,
): void {
  const occ = counts.get(name) ?? 0;
  counts.set(name, occ + 1);
  const key = `${name}#${occ}`;

  let b: BodyWalk = {
    names: new Set<string>(),
    changed: new Map<string, [usize, string]>(),
    stored: new Map<string, [usize, string]>(),
    stores: new Map<string, usize>(),
    twice: [],
    copies: new Set<string>(),
  };
  let ordered: Param[] = [];
  for (const p of params) {
    if (p.pattern.kind !== "ident" || p.pattern.name === "this") continue;
    const pname = p.pattern.name;
    if (isCopied(p.type, p.default)) {
      b.copies.add(pname);
      continue;
    }
    b.names.add(pname);
    if (p.modifiers.length > 0) b.stored.set(pname, [p.start, "keeps"]);
    ordered.push(p.clone());
  }
  walkBodyEvents(body, b);

  let sketchedParams: SketchedParam[] = [];
  for (const p of ordered) {
    if (p.pattern.kind !== "ident") continue;
    const pname = p.pattern.name;
    const stored = b.stored.get(pname);
    const changed = b.changed.get(pname);
    let mode = "Ref";
    let reason = "only read";
    if (stored !== undefined) {
      mode = "move";
      reason = modeReason(stored[1]);
    } else if (changed !== undefined) {
      mode = "Mut";
      reason = modeReason(changed[1]);
    }
    let hasType = false;
    let typeText = "";
    if (p.type !== undefined) {
      hasType = true;
      typeText = src.slice(p.type!.start as i64, p.type!.end as i64);
    }
    sketchedParams.push({
      name: pname,
      mode,
      reason,
      patternStart: p.pattern.start,
      patternEnd: p.pattern.end,
      hasType,
      typeText,
    });
  }

  const [headerStart, headerEnd] = headerSpanOf(src, declStart, bodyStart, name);
  out.push({
    key,
    name,
    headerStart,
    headerEnd,
    bodyStart,
    bodyEnd,
    params: sketchedParams,
    twice: b.twice,
  });
}

function collectFunctionsFromStmt(
  src: string,
  st: Ref<Stmt>,
  counts: Mut<Map<string, usize>>,
  out: Mut<FnRecord[]>,
): void {
  switch (st.kind) {
    case "export":
      collectFunctionsFromStmt(src, st.body, counts, out);
      return;
    case "exportDefault":
      if (st.declaration !== undefined)
        collectFunctionsFromStmt(src, st.declaration!, counts, out);
      return;
    case "function": {
      if (st.body === undefined) return;
      const from = sigEnd(st.start, st.typeParams, st.params, st.returnType);
      const open = src.indexOf("{", from as i64);
      const bodyStart =
        open >= 0 && (open as usize) < st.end ? (open as usize) : from;
      sketchFunction(
        src,
        counts,
        st.name !== "" ? st.name : "default",
        st.start,
        bodyStart,
        st.end,
        st.params,
        { of: "stmts", node: st.body! },
        out,
      );
      return;
    }
    case "class": {
      const owner = st.name !== undefined ? st.name! : "default";
      for (const m of st.members) {
        let from = m.start;
        for (const d of m.decorators) if (d.end > from) from = d.end;
        if (m.kind === "method" && m.body !== undefined) {
          const se = sigEnd(from, m.typeParams, m.params, m.returnType);
          const open = src.indexOf("{", se as i64);
          const bodyStart =
            open >= 0 && (open as usize) < m.end ? (open as usize) : se;
          sketchFunction(
            src,
            counts,
            `${owner}.${propKeyName(m.name)}`,
            m.start,
            bodyStart,
            m.end,
            m.params,
            { of: "stmts", node: m.body! },
            out,
          );
        } else if (m.kind === "constructor" && m.body !== undefined) {
          const se = sigEnd(from, [], m.params, undefined);
          const open = src.indexOf("{", se as i64);
          const bodyStart =
            open >= 0 && (open as usize) < m.end ? (open as usize) : se;
          sketchFunction(
            src,
            counts,
            `${owner}.constructor`,
            m.start,
            bodyStart,
            m.end,
            m.params,
            { of: "stmts", node: m.body! },
            out,
          );
        } else if (
          (m.kind === "get" || m.kind === "set") &&
          m.body !== undefined
        ) {
          const se = sigEnd(from, [], m.params, m.returnType);
          const open = src.indexOf("{", se as i64);
          const bodyStart =
            open >= 0 && (open as usize) < m.end ? (open as usize) : se;
          sketchFunction(
            src,
            counts,
            `${owner}.${m.kind} ${propKeyName(m.name)}`,
            m.start,
            bodyStart,
            m.end,
            m.params,
            { of: "stmts", node: m.body! },
            out,
          );
        }
      }
      return;
    }
    case "let": {
      for (const d of st.declarations) {
        const init: Ref<Expr | undefined> = d.init;
        if (d.target.kind !== "ident" || init === undefined) continue;
        if (init.kind === "function") {
          const se = sigEnd(
            init.start,
            init.typeParams,
            init.params,
            init.returnType,
          );
          const open = src.indexOf("{", se as i64);
          const bodyStart =
            open >= 0 && (open as usize) < init.end ? (open as usize) : se;
          sketchFunction(
            src,
            counts,
            d.target.name,
            d.start,
            bodyStart,
            init.end,
            init.params,
            { of: "stmts", node: init.body },
            out,
          );
        } else if (init.kind === "arrow") {
          if (Array.isArray(init.body)) {
            const se = sigEnd(
              init.start,
              init.typeParams,
              init.params,
              init.returnType,
            );
            const arrow = src.indexOf("=>", se as i64);
            const open =
              arrow >= 0 ? src.indexOf("{", arrow + 2) : src.indexOf("{", se as i64);
            const bodyStart =
              open >= 0 && (open as usize) < init.end ? (open as usize) : se;
            sketchFunction(
              src,
              counts,
              d.target.name,
              d.start,
              bodyStart,
              init.end,
              init.params,
              { of: "stmts", node: init.body },
              out,
            );
          } else {
            const bodyExpr: Ref<Expr> = init.body;
            sketchFunction(
              src,
              counts,
              d.target.name,
              d.start,
              bodyExpr.start,
              bodyExpr.end,
              init.params,
              { of: "expr", node: bodyExpr },
              out,
            );
          }
        }
      }
      return;
    }
    default:
      return;
  }
}

function pushHolder(
  text: string,
  counts: Mut<Map<string, usize>>,
  name: string,
  declStart: usize,
  declEnd: usize,
  bodyStart: usize,
  bodyEnd: usize,
  block: boolean,
  out: Mut<TransHolder[]>,
): void {
  const occ = counts.get(name) ?? 0;
  counts.set(name, occ + 1);
  out.push({
    key: `${name}#${occ}`,
    name,
    declStart,
    declEnd,
    bodyStart,
    bodyEnd,
    block,
    bodyText: text.slice(bodyStart as i64, bodyEnd as i64),
  });
}

function collectTransHoldersFromStmt(
  text: string,
  st: Ref<Stmt>,
  counts: Mut<Map<string, usize>>,
  out: Mut<TransHolder[]>,
): void {
  switch (st.kind) {
    case "export":
      collectTransHoldersFromStmt(text, st.body, counts, out);
      return;
    case "exportDefault":
      if (st.declaration !== undefined)
        collectTransHoldersFromStmt(text, st.declaration!, counts, out);
      return;
    case "function": {
      if (st.body === undefined) return;
      const se = sigEnd(st.start, st.typeParams, st.params, st.returnType);
      const open = text.indexOf("{", se as i64);
      if (open >= 0 && (open as usize) < st.end)
        pushHolder(
          text,
          counts,
          st.name !== "" ? st.name : "default",
          st.start,
          st.end,
          open as usize,
          st.end,
          true,
          out,
        );
      return;
    }
    case "class": {
      const owner = st.name !== undefined ? st.name! : "default";
      for (const m of st.members) {
        let from = m.start;
        for (const d of m.decorators) if (d.end > from) from = d.end;
        if (m.kind === "method" && m.body !== undefined) {
          const se = sigEnd(from, m.typeParams, m.params, m.returnType);
          const open = text.indexOf("{", se as i64);
          if (open >= 0 && (open as usize) < m.end)
            pushHolder(
              text,
              counts,
              `${owner}.${propKeyName(m.name)}`,
              m.start,
              m.end,
              open as usize,
              m.end,
              true,
              out,
            );
        } else if (m.kind === "constructor" && m.body !== undefined) {
          const se = sigEnd(from, [], m.params, undefined);
          const open = text.indexOf("{", se as i64);
          if (open >= 0 && (open as usize) < m.end)
            pushHolder(
              text,
              counts,
              `${owner}.constructor`,
              m.start,
              m.end,
              open as usize,
              m.end,
              true,
              out,
            );
        } else if (
          (m.kind === "get" || m.kind === "set") &&
          m.body !== undefined
        ) {
          const se = sigEnd(from, [], m.params, m.returnType);
          const open = text.indexOf("{", se as i64);
          if (open >= 0 && (open as usize) < m.end)
            pushHolder(
              text,
              counts,
              `${owner}.${m.kind} ${propKeyName(m.name)}`,
              m.start,
              m.end,
              open as usize,
              m.end,
              true,
              out,
            );
        }
      }
      return;
    }
    case "let": {
      for (const d of st.declarations) {
        const init: Ref<Expr | undefined> = d.init;
        if (d.target.kind !== "ident" || init === undefined) continue;
        if (init.kind === "function") {
          const se = sigEnd(
            init.start,
            init.typeParams,
            init.params,
            init.returnType,
          );
          const open = text.indexOf("{", se as i64);
          if (open >= 0 && (open as usize) < init.end)
            pushHolder(
              text,
              counts,
              d.target.name,
              d.start,
              init.end,
              open as usize,
              init.end,
              true,
              out,
            );
        } else if (init.kind === "arrow") {
          if (Array.isArray(init.body)) {
            const se = sigEnd(
              init.start,
              init.typeParams,
              init.params,
              init.returnType,
            );
            const arrow = text.indexOf("=>", se as i64);
            const open =
              arrow >= 0
                ? text.indexOf("{", arrow + 2)
                : text.indexOf("{", se as i64);
            if (open >= 0 && (open as usize) < init.end)
              pushHolder(
                text,
                counts,
                d.target.name,
                d.start,
                init.end,
                open as usize,
                init.end,
                true,
                out,
              );
          } else {
            const bodyExpr: Ref<Expr> = init.body;
            pushHolder(
              text,
              counts,
              d.target.name,
              d.start,
              init.end,
              bodyExpr.start,
              bodyExpr.end,
              false,
              out,
            );
          }
        }
      }
      return;
    }
    default:
      return;
  }
}

function transHoldersOf(text: string): TransHolder[] {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(text, ids);
  } catch (_e) {
    return [];
  }
  let counts = new Map<string, usize>();
  let out: TransHolder[] = [];
  for (const st of program) collectTransHoldersFromStmt(text, st, counts, out);
  return out;
}

function canonicalVirtualPath(tsPath: string): string {
  const fsh = resolve(siblingFshPath(tsPath));
  try {
    return join(realpathSync(dirname(fsh)), basename(fsh));
  } catch (_e) {
    return fsh;
  }
}

// Runs a single in-memory check on `text` as the virtual `.fsh` file `entry`, returning the
// errors that belong to `entry` (or a single error if checking failed outside `entry`).
function checkInMemory(
  entry: string,
  manifest: string | undefined,
  text: string,
): CheckFailure[] {
  let open = new Map<string, string>();
  open.set(entry, text);
  let looked: string[] = [];
  let queries = new Queries(entry, manifest, open, true);
  let session = cachedSession();
  session.checkCache = false;
  try {
    queries.checked(session, looked, undefined);
    return [];
  } catch (e) {
    if (!(e instanceof CompileError)) {
      return [
        {
          offset: 0,
          code: "E0000",
          message: e instanceof Error ? e.message : "internal error",
        },
      ];
    }
    let errs: CompileError[] = [];
    if (e.errors.length === 0) {
      errs = [e];
    } else {
      for (const one of e.errors) {
        let copy = one.clone();
        if (copy.sources.length === 0) copy.sources = [...e.sources];
        errs.push(copy);
      }
    }
    let out: CheckFailure[] = [];
    for (const one of errs) {
      const at = sourceOf(text, entry, one.start, one.sources);
      out.push({
        offset: at.offset,
        code: one.code,
        message: one.message.replace(/\s+/g, " ").trim(),
      });
    }
    return out;
  }
}

function isIdentChar(code: i64): boolean {
  return (
    (code >= 48 && code <= 57) ||
    (code >= 65 && code <= 90) ||
    (code >= 97 && code <= 122) ||
    code === 95 ||
    code === 36
  );
}

// Finds newly inserted `.clone()` calls in `afterBody` compared to `beforeBody`, returning
// `[identName, relativeLine, occurrenceOnLine]`.
function extractAddedClones(
  beforeBody: string,
  afterBody: string,
): [string, usize, usize][] {
  const beforeLines = beforeBody.split("\n");
  const afterLines = afterBody.split("\n");
  let out: [string, usize, usize][] = [];
  const count = Math.min(beforeLines.length, afterLines.length);
  for (let li: usize = 0; li < count; li++) {
    const bLine = beforeLines[li]!;
    const aLine = afterLines[li]!;
    if (bLine === aLine || !aLine.includes(".clone()")) continue;
    let searchFrom: i64 = 0;
    for (;;) {
      const idx = aLine.indexOf(".clone()", searchFrom);
      if (idx < 0) break;
      searchFrom = idx + 8;
      // Walk backwards from `idx` to find the identifier being cloned.
      let end = idx as usize;
      if (end > 0 && aLine.charCodeAt(end - 1) === 41) end -= 1;
      let start = end;
      while (start > 0 && isIdentChar(aLine.charCodeAt(start - 1) as i64))
        start -= 1;
      if (start === end) continue;
      const ident = aLine.slice(start as i64, end as i64);
      // Count which occurrence of `ident` on this line precedes `start`.
      let occ: usize = 0;
      let scan: i64 = 0;
      for (;;) {
        const hit = aLine.indexOf(ident, scan);
        if (hit < 0 || (hit as usize) >= start) break;
        const leftOk =
          hit === 0 || !isIdentChar(aLine.charCodeAt((hit - 1) as usize) as i64);
        const rightAt = (hit as usize) + ident.length;
        const rightOk =
          rightAt >= aLine.length || !isIdentChar(aLine.charCodeAt(rightAt) as i64);
        if (leftOk && rightOk) occ += 1;
        scan = hit + (ident.length as i64);
      }
      out.push([ident, li, occ]);
    }
  }
  return out;
}

// Maps `[ident, relLine, occ]` inside a function body back to `[start, end]` in original `src`.
function locateIdentInOrigBody(
  src: string,
  origBodyStart: usize,
  origBodyEnd: usize,
  ident: string,
  relLine: usize,
  occ: usize,
): [usize, usize] | undefined {
  const body = src.slice(origBodyStart as i64, origBodyEnd as i64);
  const bodyLines = body.split("\n");
  if (relLine >= bodyLines.length) return undefined;
  let lineStartOffset = origBodyStart;
  for (let i: usize = 0; i < relLine; i++)
    lineStartOffset += bodyLines[i]!.length + 1;
  const line = bodyLines[relLine]!;
  let seen: usize = 0;
  let scan: i64 = 0;
  for (;;) {
    const hit = line.indexOf(ident, scan);
    if (hit < 0) return undefined;
    const leftOk =
      hit === 0 || !isIdentChar(line.charCodeAt((hit - 1) as usize) as i64);
    const rightAt = (hit as usize) + ident.length;
    const rightOk =
      rightAt >= line.length || !isIdentChar(line.charCodeAt(rightAt) as i64);
    if (leftOk && rightOk) {
      if (seen === occ) {
        const s = lineStartOffset + (hit as usize);
        return [s, s + ident.length];
      }
      seen += 1;
    }
    scan = hit + (ident.length as i64);
  }
}

// Rewrites a single parameter's `Ref<T> /* fish: review */` or `Mut<T> /* fish: review */`
// wrapper inside `holder`'s signature slice in `text` to `targetMode` ("Mut" or "move").
function rewriteParamModeInHeader(
  text: string,
  declStart: usize,
  bodyStart: usize,
  paramName: string,
  fromMode: string,
  toMode: string,
): string | undefined {
  const header = text.slice(declStart as i64, bodyStart as i64);
  const prefix = `${paramName}: ${fromMode}<`;
  const idx = header.indexOf(prefix);
  if (idx < 0) return undefined;
  const openAngle = (idx as usize) + prefix.length - 1;
  let depth: usize = 0;
  let closeAngle: i64 = -1;
  for (let i = openAngle; i < header.length; i++) {
    const c = header.charCodeAt(i);
    if (c === 60) depth += 1;
    else if (c === 62) {
      depth -= 1;
      if (depth === 0) {
        closeAngle = i as i64;
        break;
      }
    }
  }
  if (closeAngle < 0) return undefined;
  const inner = header.slice((openAngle + 1) as i64, closeAngle);
  let afterClose = (closeAngle as usize) + 1;
  const marker = " /* fish: review */";
  if (header.slice(afterClose as i64).startsWith(marker))
    afterClose += marker.length;
  const replacement =
    toMode === "move"
      ? `${paramName}: ${inner}`
      : `${paramName}: ${toMode}<${inner}>`;
  const absStart = declStart + (idx as usize);
  const absEnd = declStart + afterClose;
  return (
    text.slice(0, absStart as i64) + replacement + text.slice(absEnd as i64)
  );
}

// Analyzes an open TypeScript file using the ownership sketch and per-function Fish checker
// trials. Purely in-memory: never writes files to disk.
export function analyzeTsOwnership(path: string, text: string): TsAnalysis {
  if (path.endsWith(".d.ts") || path.endsWith(".d.mts"))
    return { paramHints: [], cloneHints: [], refusals: [] };

  let ids: { last: usize } = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(text, ids);
  } catch (_e) {
    return { paramHints: [], cloneHints: [], refusals: [] };
  }

  let fnCounts = new Map<string, usize>();
  let fns: FnRecord[] = [];
  for (const st of program) collectFunctionsFromStmt(text, st, fnCounts, fns);
  if (fns.length === 0)
    return { paramHints: [], cloneHints: [], refusals: [] };

  // Translate to Fish syntax in memory using the port skeleton pipeline.
  let translated = "";
  let canTranslate = true;
  try {
    translated = skeletonText(path, text).text;
  } catch (_e) {
    canTranslate = false;
  }

  let lines = new Lines();
  let cloneMap = new Map<string, TsCloneHint>();
  let refusals: TsRefusal[] = [];

  if (canTranslate) {
    const entry = canonicalVirtualPath(path);
    const projectRoot = dirname(entry);
    const manifest = findManifest(projectRoot);

    // Step 1: Settle failing bodies in memory while keeping all clean functions intact so
    // callee ownership constraints remain accurate during per-function trials.
    let transBodies = new Map<string, string>();
    for (const h of transHoldersOf(translated)) transBodies.set(h.key, h.bodyText);

    let settledBase = translated;
    let failingKeys = new Set<string>();
    const maxSettleRounds: usize = fns.length + 6;
    for (let round: usize = 0; round < maxSettleRounds; round++) {
      const errs = checkInMemory(entry, manifest, settledBase);
      if (errs.length === 0) break;
      const curHolders = transHoldersOf(settledBase);
      let stubbedAny = false;
      // Stub each failing function body found in this round.
      let toStub: TransHolder[] = [];
      let seenKeys = new Set<string>();
      for (const err of errs) {
        let best: TransHolder | undefined = undefined;
        for (const h of curHolders) {
          if (err.offset < h.declStart || err.offset >= h.declEnd) continue;
          if (/^(\{\s*)?todo\(/.test(h.bodyText)) continue;
          if (
            best === undefined ||
            h.bodyEnd - h.bodyStart < best!.bodyEnd - best!.bodyStart
          )
            best = h.clone();
        }
        if (best !== undefined && !seenKeys.has(best!.key)) {
          seenKeys.add(best!.key);
          failingKeys.add(best!.key);
          toStub.push(best!);
        }
      }
      if (toStub.length > 0) {
        toStub.sort((a, b) =>
          a.bodyStart > b.bodyStart ? -1 : a.bodyStart < b.bodyStart ? 1 : 0,
        );
        for (const h of toStub) {
          const replacement = h.block ? '{ todo("trial"); }' : 'todo("trial")';
          settledBase =
            settledBase.slice(0, h.bodyStart as i64) +
            replacement +
            settledBase.slice(h.bodyEnd as i64);
          stubbedAny = true;
        }
      }
      if (!stubbedAny) {
        // Error lies outside any function body; comment out its top-level statement so
        // individual functions can still be trialed.
        let pIds: { last: usize } = { last: 0 };
        let stmts: Stmt[];
        try {
          stmts = parse(settledBase, pIds);
        } catch (_e) {
          break;
        }
        let commented = false;
        const firstOff = errs[0]!.offset;
        for (const st of stmts) {
          if (firstOff < st.start || firstOff >= st.end) continue;
          const written = settledBase.slice(st.start as i64, st.end as i64);
          const repl = written
            .split("\n")
            .map((l) => `// ${l}`)
            .join("\n");
          settledBase =
            settledBase.slice(0, st.start as i64) +
            repl +
            settledBase.slice(st.end as i64);
          commented = true;
          break;
        }
        if (!commented) break;
      }
    }

    // Step 2: Run per-function trials on every function that failed the initial check.
    for (let fi: usize = 0; fi < fns.length; fi++) {
      const fnKey = fns[fi]!.key;
      if (!failingKeys.has(fnKey)) continue;
      const origBody = transBodies.get(fnKey);
      if (origBody === undefined) continue;
      const baseHolders = transHoldersOf(settledBase);
      let baseHolder: TransHolder | undefined = undefined;
      for (const h of baseHolders) {
        if (h.key === fnKey) {
          baseHolder = h.clone();
          break;
        }
      }
      if (baseHolder === undefined) continue;

      const trialText =
        settledBase.slice(0, baseHolder!.bodyStart as i64) +
        origBody! +
        settledBase.slice(baseHolder!.bodyEnd as i64);

      let converged = false;
      let finalText = trialText;
      let lastReason = "";

      // First try upgrading any sketched Ref/Mut parameter mode (Ref -> Mut, Ref/Mut -> move)
      // when that alone makes the function check cleanly without inserting a clone.
      const paramCount = fns[fi]!.params.length;
      for (let pi: usize = 0; pi < paramCount && !converged; pi++) {
        const pName = fns[fi]!.params[pi]!.name;
        const pMode = fns[fi]!.params[pi]!.mode;
        if (pMode !== "Ref" && pMode !== "Mut") continue;
        const candidates: string[] =
          pMode === "Ref" ? ["Mut", "move"] : ["move"];
        for (const nextMode of candidates) {
          const curH = transHoldersOf(trialText).find((h) => h.key === fnKey);
          if (curH === undefined) continue;
          const rewritten = rewriteParamModeInHeader(
            trialText,
            curH!.declStart,
            curH!.bodyStart,
            pName,
            pMode,
            nextMode,
          );
          if (rewritten === undefined) continue;
          const errs = checkInMemory(entry, manifest, rewritten!);
          if (errs.length === 0) {
            converged = true;
            finalText = rewritten!;
            fns[fi]!.params[pi]!.mode = nextMode;
            fns[fi]!.params[pi]!.reason =
              nextMode === "Mut"
                ? "mutated in body (verified by checker)"
                : "moved in body (verified by checker)";
            break;
          }
        }
      }

      // Next run the auto-fixer to detect needed `.clone()` / `let` fixes or collect
      // the remaining checker refusal.
      if (!converged) {
        try {
          let open = new Map<string, string>();
          open.set(entry, trialText);
          const report = fixBuffers(
            entry,
            manifest,
            projectRoot,
            open,
            true,
            TRIAL_MAX_STEPS,
          );
          if (report.remaining.length === 0) {
            converged = true;
            finalText = report.edited.get(entry) ?? trialText;
          } else {
            const firstErr: Ref<CompileError> = report.remaining[0]!;
            lastReason = `${firstErr.code} ${firstErr.message.replace(/\s+/g, " ").trim()}`;
          }
        } catch (e) {
          lastReason = e instanceof Error ? e.message : "check failed";
        }
      }

      // If still not converged, combine parameter-mode upgrades with fixBuffers (for
      // functions that need both a parameter mode upgrade and a `.clone()` / `let` fix).
      if (!converged) {
        for (let pi: usize = 0; pi < paramCount && !converged; pi++) {
          const pName = fns[fi]!.params[pi]!.name;
          const pMode = fns[fi]!.params[pi]!.mode;
          if (pMode !== "Ref" && pMode !== "Mut") continue;
          const candidates: string[] =
            pMode === "Ref" ? ["Mut", "move"] : ["move"];
          for (const nextMode of candidates) {
            const curH = transHoldersOf(trialText).find((h) => h.key === fnKey);
            if (curH === undefined) continue;
            const rewritten = rewriteParamModeInHeader(
              trialText,
              curH!.declStart,
              curH!.bodyStart,
              pName,
              pMode,
              nextMode,
            );
            if (rewritten === undefined) continue;
            try {
              let open = new Map<string, string>();
              open.set(entry, rewritten!);
              const rep = fixBuffers(
                entry,
                manifest,
                projectRoot,
                open,
                true,
                TRIAL_MAX_STEPS,
              );
              if (rep.remaining.length === 0) {
                converged = true;
                finalText = rep.edited.get(entry) ?? rewritten!;
                fns[fi]!.params[pi]!.mode = nextMode;
                fns[fi]!.params[pi]!.reason =
                  nextMode === "Mut"
                    ? "mutated in body (verified by checker)"
                    : "moved in body (verified by checker)";
                break;
              }
            } catch (_e) {}
          }
        }
      }

      if (converged) {
        const afterHolder = transHoldersOf(finalText).find(
          (h) => h.key === fnKey,
        );
        if (afterHolder !== undefined) {
          const added = extractAddedClones(origBody!, afterHolder!.bodyText);
          for (const [ident, relLine, occ] of added) {
            const span = locateIdentInOrigBody(
              text,
              fns[fi]!.bodyStart,
              fns[fi]!.bodyEnd,
              ident,
              relLine,
              occ,
            );
            if (span === undefined) continue;
            const start = posAt(lines, text, span![0]);
            const end = posAt(lines, text, span![1]);
            const cKey = `${start.line}:${ident}`;
            if (!cloneMap.has(cKey)) {
              cloneMap.set(cKey, {
                name: ident,
                reason: `value '${ident}' is used after being moved`,
                start,
                end,
              });
            }
          }
        }
      } else {
        refusals.push({
          name: fns[fi]!.name,
          reason: lastReason !== "" ? lastReason : "refused by Fish checker",
          start: posAt(lines, text, fns[fi]!.headerStart),
          end: posAt(lines, text, fns[fi]!.headerEnd),
        });
      }
    }
  }

  // Also include syntactic `twice` clone sites from the ownership sketch if not already
  // recorded by the checker trial.
  for (const fn of fns) {
    for (const tw of fn.twice) {
      const start = posAt(lines, text, tw.start);
      const end = posAt(lines, text, tw.end);
      const cKey = `${start.line}:${tw.name}`;
      if (!cloneMap.has(cKey)) {
        cloneMap.set(cKey, {
          name: tw.name,
          reason: `'${tw.name}' is stored more than once`,
          start,
          end,
        });
      }
    }
  }

  let paramHints: TsParamHint[] = [];
  for (const fn of fns) {
    for (const p of fn.params) {
      paramHints.push({
        name: p.name,
        mode: p.mode,
        reason: p.reason,
        start: posAt(lines, text, p.patternStart),
        end: posAt(lines, text, p.patternEnd),
      });
    }
  }

  let cloneHints: TsCloneHint[] = [];
  for (const c of cloneMap.values()) cloneHints.push(c.clone());

  return { paramHints, cloneHints, refusals };
}

function shorten(s: string, limit: usize): string {
  if (s.length <= limit) return s;
  return s.slice(0, (limit - 3) as i64) + "...";
}

// Formats a cached `TsAnalysis` into LSP inlay hints within `range`.
export function tsInlayHints(
  analysis: Ref<TsAnalysis>,
  range: Ref<TsRange>,
  borrowMode: string = "all",
): TsHint[] {
  let out: TsHint[] = [];
  if (borrowMode !== "off") {
    for (const p of analysis.paramHints) {
      if (borrowMode === "mutAndMove" && p.mode === "Ref") continue;
      if (!inRange(p.start, range)) continue;
      const explain =
        p.mode === "Ref"
          ? `Fish would borrow '${p.name}' as Ref (${p.reason})`
          : p.mode === "Mut"
            ? `Fish would mutably borrow '${p.name}' as Mut (${p.reason})`
            : `Fish would move '${p.name}' by value (${p.reason})`;
      out.push({
        position: { line: p.start.line, character: p.start.character },
        label: p.mode,
        paddingRight: true,
        tooltip: explain,
      });
    }
  }
  for (const c of analysis.cloneHints) {
    if (!inRange(c.end, range)) continue;
    out.push({
      position: { line: c.end.line, character: c.end.character },
      label: "clone",
      paddingLeft: true,
      tooltip: `Fish would need '.clone()' on '${c.name}' (${c.reason})`,
    });
  }
  for (const r of analysis.refusals) {
    if (!inRange(r.end, range)) continue;
    out.push({
      position: { line: r.end.line, character: r.end.character },
      label: `fish: refused: ${shorten(r.reason, 48)}`,
      paddingLeft: true,
      tooltip: `Fish checker refuses '${r.name}': ${r.reason}`,
    });
  }
  return out;
}

// Formats checker refusals from `TsAnalysis` as informational LSP diagnostics (`source: "fish-port"`).
export function tsRefusalDiagnostics(analysis: Ref<TsAnalysis>): TsDiagnostic[] {
  let out: TsDiagnostic[] = [];
  for (const r of analysis.refusals) {
    out.push({
      range: {
        start: { line: r.start.line, character: r.start.character },
        end: { line: r.end.line, character: r.end.character },
      },
      severity: 3,
      code: "fish-refused",
      source: "fish-port",
      message: `Fish checker refuses '${r.name}': ${r.reason}`,
    });
  }
  return out;
}

// Formats hover markdown when the cursor sits on a hinted parameter, clone site, or refused function.
export function tsHoverAt(
  analysis: Ref<TsAnalysis>,
  at: Ref<TsPosition>,
): { value: string; range: TsRange } | undefined {
  for (const p of analysis.paramHints) {
    const r: TsRange = {
      start: { line: p.start.line, character: p.start.character },
      end: { line: p.end.line, character: p.end.character },
    };
    if (!inRange(at, r)) continue;
    const desc =
      p.mode === "Ref"
        ? `Fish ownership hint: \`${p.name}\` would be **borrowed** (\`Ref\`) - ${p.reason}.`
        : p.mode === "Mut"
          ? `Fish ownership hint: \`${p.name}\` would be **mutably borrowed** (\`Mut\`) - ${p.reason}.`
          : `Fish ownership hint: \`${p.name}\` would be **moved** (\`move\`) - ${p.reason}.`;
    return { value: desc, range: r };
  }
  for (const c of analysis.cloneHints) {
    const r: TsRange = {
      start: { line: c.start.line, character: c.start.character },
      end: { line: c.end.line, character: c.end.character },
    };
    if (!inRange(at, r)) continue;
    return {
      value: `Fish ownership hint: \`${c.name}\` would need \`.clone()\` - ${c.reason}.`,
      range: r,
    };
  }
  for (const ref of analysis.refusals) {
    const r: TsRange = {
      start: { line: ref.start.line, character: ref.start.character },
      end: { line: ref.end.line, character: ref.end.character },
    };
    if (!inRange(at, r)) continue;
    return {
      value: `Fish checker refuses \`${ref.name}\`: ${ref.reason}`,
      range: r,
    };
  }
  return undefined;
}
