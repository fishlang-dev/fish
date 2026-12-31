// Type-aware truthiness rewriting for `fishc port` and `fishc lint --fix`.
// Queries the checker for the real type of each non-boolean truthiness expression
// (`if (t)`, `if (!t)`, `while (t)`, `t ? a : b`, `!!t`, `!t`, `.filter(Boolean)`,
// and `x || d` / `a && b`) and rewrites it to an explicit Fish comparison or fallback.
import { dirname, resolve } from "std:path";
import { analyze } from "./analysis.fsh";
import { CompileError, sourceOf } from "./diag.fsh";
import { cachedSession } from "./mathlib.fsh";
import { message } from "./messages.fsh";
import { directive, type Edit, type Hit } from "./migrate.fsh";
import { forEachChild, type AnyNode, type Ids } from "./nodes.fsh";
import { parse, parseWithComments, type Expr, type Stmt } from "./parser.fsh";
import { allowsOf, commentSuppressions, suppressed } from "./suppress.fsh";

export type TruthinessResult = {
  text: string;
  fixed: usize;
};

type PrimitiveKind =
  | "object"
  | "string"
  | "int"
  | "float"
  | "boolean"
  | "bigint"
  | "null"
  | "unknown";

type TypeInfo = {
  kind: PrimitiveKind;
  nullable: boolean;
};

type ReplKind = "atom" | "cmp" | "and" | "or" | "nullish" | "cond";

type NodeRec = {
  of: string;
  kind: string;
  op: string;
  name: string;
  start: usize;
  end: usize;
  parent: i64;
  slot: string;
  left: i64;
  right: i64;
  operand: i64;
  cond: i64;
  callee: i64;
  args: i64[];
  optional: boolean;
  isZeroNum: boolean;
  isEmptyStr: boolean;
  isFalseBool: boolean;
  isZeroBigInt: boolean;
  repeatable: boolean;
};

type PlannedEdit = {
  start: usize;
  end: usize;
  text: string;
  shown: string;
};

const MAX_ROUNDS: usize = 64;

const INT_TYPES = new Set<string>([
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
]);

const FLOAT_TYPES = new Set<string>(["f32", "f64", "number"]);

// Splits `s` on single-character `sep` at top-level nesting depth (outside `<>`, `()`, `{}`,
// `[]`, and string literals).
function splitTopLevel(s: string, sep: string): string[] {
  let parts: string[] = [];
  let depth: i64 = 0;
  let quote = "";
  let start: usize = 0;
  for (let i: usize = 0; i < s.length; i++) {
    const ch = s.charAt(i as i64);
    if (quote !== "") {
      if (ch === "\\") {
        i++;
        continue;
      }
      if (ch === quote) quote = "";
      continue;
    }
    if (ch === `"` || ch === "'") {
      quote = ch;
      continue;
    }
    if (ch === "(" || ch === "[" || ch === "{" || ch === "<") {
      depth++;
      continue;
    }
    if (ch === ")" || ch === "]" || ch === "}" || ch === ">") {
      if (ch === ">" && i > 0 && s.charAt((i - 1) as i64) === "=") continue;
      if (depth > 0) depth--;
      continue;
    }
    if (depth === 0 && ch === sep) {
      parts.push(s.slice(start as i64, i as i64).trim());
      start = i + 1;
    }
  }
  parts.push(s.slice(start as i64).trim());
  return parts;
}

// Removes balanced outer `(...)` and outer `Ref<...>` / `Mut<...>` wrappers.
function unwrapOuter(raw: string): string {
  let s = raw.trim();
  for (;;) {
    if (s.startsWith("(") && s.endsWith(")")) {
      let depth: i64 = 0;
      let balanced = true;
      for (let i: usize = 0; i < s.length - 1; i++) {
        const ch = s.charAt(i as i64);
        if (ch === "(") depth++;
        else if (ch === ")") {
          depth--;
          if (depth === 0) {
            balanced = false;
            break;
          }
        }
      }
      if (balanced) {
        s = s.slice(1, -1).trim();
        continue;
      }
    }
    if (
      (s.startsWith("Ref<") || s.startsWith("Mut<")) &&
      s.endsWith(">") &&
      matchesFullAngle(s, 3)
    ) {
      s = s.slice(4, -1).trim();
      continue;
    }
    break;
  }
  return s;
}

function matchesFullAngle(s: string, openAt: usize): boolean {
  let depth: i64 = 0;
  for (let i = openAt; i < s.length; i++) {
    const ch = s.charAt(i as i64);
    if (ch === "<") depth++;
    else if (ch === ">") {
      if (i > 0 && s.charAt((i - 1) as i64) === "=") continue;
      depth--;
      if (depth === 0) return i === s.length - 1;
    }
  }
  return false;
}

function classifySingle(raw: string): PrimitiveKind {
  let s = unwrapOuter(raw);
  if (s.startsWith("Brand<") && s.endsWith(">") && matchesFullAngle(s, 5)) {
    const inner = s.slice(6, -1);
    const args = splitTopLevel(inner, ",");
    if (args.length > 0) s = unwrapOuter(args[0]!);
  }
  if (s.startsWith("Unit<") && s.endsWith(">") && matchesFullAngle(s, 4)) {
    const inner = s.slice(5, -1);
    const args = splitTopLevel(inner, ",");
    if (args.length > 0) s = unwrapOuter(args[0]!);
  }
  // Refinement intersections such as `i64 & Range<0, 100>` inherit their base primitive kind.
  const ampParts = splitTopLevel(s, "&");
  if (ampParts.length > 1) s = unwrapOuter(ampParts[0]!);
  if (s === "boolean" || s === "true" || s === "false") return "boolean";
  if (
    s === "string" ||
    (s.length >= 2 &&
      ((s.startsWith(`"`) && s.endsWith(`"`)) ||
        (s.startsWith("'") && s.endsWith("'"))))
  )
    return "string";
  if (INT_TYPES.has(s)) return "int";
  if (FLOAT_TYPES.has(s)) return "float";
  if (s === "bigint") return "bigint";
  if (s === "null" || s === "undefined") return "null";
  if (
    s === "" ||
    s === "unknown" ||
    s === "any" ||
    s === "Json" ||
    s === "never"
  )
    return "unknown";
  return "object";
}

// Classifies a checker-printed type string (from `typing.show()`) into its truthiness category.
export function classifyType(raw: string): TypeInfo {
  let s = unwrapOuter(raw);
  let nullable = false;
  if (s.startsWith("Option<") && s.endsWith(">") && matchesFullAngle(s, 6)) {
    nullable = true;
    s = unwrapOuter(s.slice(7, -1));
  }
  const members = splitTopLevel(s, "|");
  let nonNull: string[] = [];
  for (const m of members) {
    const trimmed = unwrapOuter(m);
    if (trimmed === "null" || trimmed === "undefined") nullable = true;
    else if (trimmed !== "") nonNull.push(trimmed);
  }
  if (nonNull.length === 0) return { kind: "null", nullable: true };
  let combined = classifySingle(nonNull[0]!);
  for (let i: usize = 1; i < nonNull.length; i++) {
    const next = classifySingle(nonNull[i]!);
    if (next !== combined) return { kind: "unknown", nullable };
  }
  return { kind: combined, nullable };
}

function exprRepeatable(e: Ref<Expr>): boolean {
  if (
    e.kind === "ident" ||
    e.kind === "this" ||
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "string" ||
    e.kind === "bool" ||
    e.kind === "null" ||
    e.kind === "bigint"
  )
    return true;
  return e.kind === "member" && !e.optional && exprRepeatable(e.object);
}

function visitIndexNode(
  n: AnyNode,
  parent: i64,
  slot: string,
  nodes: Mut<NodeRec[]>,
): i64 {
  const idx = nodes.length as i64;
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    let op = "";
    let name = "";
    let optional = false;
    let isZeroNum = false;
    let isEmptyStr = false;
    let isFalseBool = false;
    let isZeroBigInt = false;
    if (e.kind === "unary" || e.kind === "binary") op = e.op;
    else if (e.kind === "ident") name = e.name;
    else if (e.kind === "member") {
      name = e.name;
      optional = e.optional;
    } else if (e.kind === "call") {
      optional = e.optional;
    } else if (e.kind === "int") {
      isZeroNum = e.value === 0n;
    } else if (e.kind === "float") {
      isZeroNum = e.value === 0;
    } else if (e.kind === "string") {
      isEmptyStr = e.value === "";
    } else if (e.kind === "bool") {
      isFalseBool = !e.value;
    } else if (e.kind === "bigint") {
      isZeroBigInt = e.value === 0n;
    }
    nodes.push({
      of: "expr",
      kind: e.kind,
      op,
      name,
      start: e.start,
      end: e.end,
      parent,
      slot,
      left: -1,
      right: -1,
      operand: -1,
      cond: -1,
      callee: -1,
      args: [],
      optional,
      isZeroNum,
      isEmptyStr,
      isFalseBool,
      isZeroBigInt,
      repeatable: exprRepeatable(e),
    });
    if (e.kind === "unary") {
      nodes[idx as usize]!.operand = visitIndexNode(
        { of: "expr", node: e.operand },
        idx,
        "operand",
        nodes,
      );
    } else if (e.kind === "binary") {
      nodes[idx as usize]!.left = visitIndexNode(
        { of: "expr", node: e.left },
        idx,
        "left",
        nodes,
      );
      nodes[idx as usize]!.right = visitIndexNode(
        { of: "expr", node: e.right },
        idx,
        "right",
        nodes,
      );
    } else if (e.kind === "conditional") {
      nodes[idx as usize]!.cond = visitIndexNode(
        { of: "expr", node: e.cond },
        idx,
        "cond",
        nodes,
      );
      visitIndexNode({ of: "expr", node: e.then }, idx, "then", nodes);
      visitIndexNode({ of: "expr", node: e.else }, idx, "else", nodes);
    } else if (e.kind === "call") {
      nodes[idx as usize]!.callee = visitIndexNode(
        { of: "expr", node: e.callee },
        idx,
        "callee",
        nodes,
      );
      let argIds: i64[] = [];
      for (const a of e.args)
        argIds.push(visitIndexNode({ of: "expr", node: a }, idx, "arg", nodes));
      nodes[idx as usize]!.args = argIds;
    } else {
      forEachChild(n, (c) => {
        visitIndexNode(c, idx, "child", nodes);
      });
    }
    return idx;
  }
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    nodes.push({
      of: "stmt",
      kind: s.kind,
      op: "",
      name: "",
      start: s.start,
      end: s.end,
      parent,
      slot,
      left: -1,
      right: -1,
      operand: -1,
      cond: -1,
      callee: -1,
      args: [],
      optional: false,
      isZeroNum: false,
      isEmptyStr: false,
      isFalseBool: false,
      isZeroBigInt: false,
      repeatable: false,
    });
    if (s.kind === "if") {
      nodes[idx as usize]!.cond = visitIndexNode(
        { of: "expr", node: s.cond },
        idx,
        "cond",
        nodes,
      );
      for (const st of s.then)
        visitIndexNode({ of: "stmt", node: st }, idx, "then", nodes);
      if (s.else !== undefined)
        for (const st of s.else!)
          visitIndexNode({ of: "stmt", node: st }, idx, "else", nodes);
    } else if (s.kind === "while") {
      nodes[idx as usize]!.cond = visitIndexNode(
        { of: "expr", node: s.cond },
        idx,
        "cond",
        nodes,
      );
      for (const st of s.body)
        visitIndexNode({ of: "stmt", node: st }, idx, "body", nodes);
    } else if (s.kind === "doWhile") {
      for (const st of s.body)
        visitIndexNode({ of: "stmt", node: st }, idx, "body", nodes);
      nodes[idx as usize]!.cond = visitIndexNode(
        { of: "expr", node: s.cond },
        idx,
        "cond",
        nodes,
      );
    } else if (s.kind === "for") {
      if (s.init !== undefined)
        visitIndexNode({ of: "stmt", node: s.init! }, idx, "init", nodes);
      if (s.test !== undefined)
        nodes[idx as usize]!.cond = visitIndexNode(
          { of: "expr", node: s.test! },
          idx,
          "cond",
          nodes,
        );
      if (s.update !== undefined)
        visitIndexNode({ of: "expr", node: s.update! }, idx, "update", nodes);
      for (const st of s.body)
        visitIndexNode({ of: "stmt", node: st }, idx, "body", nodes);
    } else {
      forEachChild(n, (c) => {
        visitIndexNode(c, idx, "child", nodes);
      });
    }
    return idx;
  }
  forEachChild(n, (c) => {
    visitIndexNode(c, parent, slot, nodes);
  });
  return parent;
}

// Builds a flat parent-linked index of all statements and expressions in `program`.
function buildIndex(program: Ref<Stmt[]>): NodeRec[] {
  let nodes: NodeRec[] = [];
  for (const s of program)
    visitIndexNode({ of: "stmt", node: s }, -1, "top", nodes);
  return nodes;
}

// Finds the expression node with exact span `(start, end)`.
function findExprAt(nodes: Ref<NodeRec[]>, start: usize, end: usize): i64 {
  for (let i: usize = 0; i < nodes.length; i++) {
    const r: Ref<NodeRec> = nodes[i]!;
    if (r.of === "expr" && r.start === start && r.end === end) return i as i64;
  }
  return -1;
}

function isAtomicOrPostfix(r: Ref<NodeRec>): boolean {
  return (
    r.kind === "ident" ||
    r.kind === "this" ||
    r.kind === "member" ||
    r.kind === "index" ||
    r.kind === "call" ||
    r.kind === "int" ||
    r.kind === "float" ||
    r.kind === "string" ||
    r.kind === "template" ||
    r.kind === "bool" ||
    r.kind === "null" ||
    r.kind === "bigint" ||
    r.kind === "array" ||
    r.kind === "object" ||
    r.kind === "new"
  );
}

// Returns `src` slice for `idx`, wrapped in parentheses when needed as an operand of `===`, `!==`,
// `.length`, or `??`.
function operandText(src: string, nodes: Ref<NodeRec[]>, idx: i64): string {
  const r: Ref<NodeRec> = nodes[idx as usize]!;
  const raw = src.slice(r.start as i64, r.end as i64);
  if (isAtomicOrPostfix(r)) return raw;
  return `(${raw})`;
}

// Whether `src` already wraps `[start, end)` in an explicit `(...)` pair belonging to a grouping
// expression (not `if (...)` / `while (...)` / `call(...)`).
function hasExplicitParens(src: string, start: usize, end: usize): boolean {
  let l: i64 = (start as i64) - 1;
  while (l >= 0 && /\s/.test(src.charAt(l))) l--;
  let r: i64 = end as i64;
  while (r < (src.length as i64) && /\s/.test(src.charAt(r))) r++;
  return (
    l >= 0 &&
    r < (src.length as i64) &&
    src.charAt(l) === "(" &&
    src.charAt(r) === ")"
  );
}

// Wraps `text` in `(...)` if placing a `kind` expression in `(parentIdx, slot)` could alter
// operator precedence.
function wrapIfNeeded(
  src: string,
  nodes: Ref<NodeRec[]>,
  replaceStart: usize,
  replaceEnd: usize,
  parentIdx: i64,
  slot: string,
  text: string,
  kind: ReplKind,
): string {
  if (kind === "atom" || parentIdx < 0) return text;
  const p: Ref<NodeRec> = nodes[parentIdx as usize]!;
  if (p.of === "stmt") return text;
  if (p.kind === "call" && slot === "arg") return text;
  if (
    p.kind === "assign" ||
    p.kind === "array" ||
    p.kind === "object" ||
    p.kind === "arrow"
  )
    return text;
  if (p.kind === "conditional") {
    if (slot === "cond" && kind === "cond") {
      return hasExplicitParens(src, replaceStart, replaceEnd)
        ? text
        : `(${text})`;
    }
    return text;
  }
  let needs = false;
  if (p.kind === "unary") {
    needs = true;
  } else if (
    p.kind === "member" ||
    p.kind === "index" ||
    (p.kind === "call" && slot === "callee") ||
    p.kind === "as"
  ) {
    needs = true;
  } else if (p.kind === "binary") {
    if (p.op === "||") {
      needs = kind === "nullish" || kind === "cond";
    } else if (p.op === "&&") {
      needs = kind === "or" || kind === "nullish" || kind === "cond";
    } else {
      needs = true;
    }
  }
  if (!needs) return text;
  return hasExplicitParens(src, replaceStart, replaceEnd) ? text : `(${text})`;
}

// Whether expression `idx` sits in a boolean context (`if`, `while`, `doWhile`, `for`, `?:` test,
// unary `!`, or inside `&&`/`||` chains leading to one).
function isBooleanContext(nodes: Ref<NodeRec[]>, idx: i64): boolean {
  let cur = idx;
  for (;;) {
    const r: Ref<NodeRec> = nodes[cur as usize]!;
    if (r.parent < 0) return false;
    const p: Ref<NodeRec> = nodes[r.parent as usize]!;
    if (
      p.of === "stmt" &&
      (p.kind === "if" ||
        p.kind === "while" ||
        p.kind === "doWhile" ||
        p.kind === "for") &&
      r.slot === "cond"
    )
      return true;
    if (p.of === "expr" && p.kind === "conditional" && r.slot === "cond")
      return true;
    if (p.of === "expr" && p.kind === "unary" && p.op === "!") return true;
    if (
      p.of === "expr" &&
      p.kind === "binary" &&
      (p.op === "&&" || p.op === "||")
    ) {
      cur = r.parent;
      continue;
    }
    return false;
  }
}

// Builds the truthy boolean test for `operandIdx` given its checker-reported `info`.
function buildTruthy(
  src: string,
  nodes: Ref<NodeRec[]>,
  operandIdx: i64,
  info: Ref<TypeInfo>,
): { text: string; kind: ReplKind } | undefined {
  const r: Ref<NodeRec> = nodes[operandIdx as usize]!;
  const raw = src.slice(r.start as i64, r.end as i64);
  const atom = operandText(src, nodes, operandIdx);
  if (info.kind === "unknown") return undefined;
  if (info.kind === "null") return { text: "false", kind: "atom" };
  if (info.kind === "boolean") {
    if (info.nullable) return { text: `${atom} === true`, kind: "cmp" };
    return { text: raw, kind: "atom" };
  }
  if (info.kind === "object") {
    if (info.nullable) return { text: `${atom} !== null`, kind: "cmp" };
    return undefined;
  }
  if (info.kind === "string") {
    if (!info.nullable) return { text: `${atom}.length > 0`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} !== null && ${atom}.length > 0`, kind: "and" };
    return { text: `(${raw} ?? "").length > 0`, kind: "cmp" };
  }
  if (info.kind === "int") {
    if (!info.nullable) return { text: `${atom} !== 0`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} !== null && ${atom} !== 0`, kind: "and" };
    return { text: `(${raw} ?? 0) !== 0`, kind: "cmp" };
  }
  if (info.kind === "float") {
    if (!info.nullable) {
      if (r.repeatable)
        return {
          text: `${atom} !== 0 && !Number.isNaN(${raw})`,
          kind: "and",
        };
      return {
        text: `(() => { const _t = ${raw}; return _t !== 0 && !Number.isNaN(_t); })()`,
        kind: "atom",
      };
    }
    if (r.repeatable)
      return {
        text: `${atom} !== null && ${atom} !== 0 && !Number.isNaN(${raw})`,
        kind: "and",
      };
    return {
      text: `(() => { const _t = ${raw}; return _t !== null && _t !== 0 && !Number.isNaN(_t); })()`,
      kind: "atom",
    };
  }
  if (info.kind === "bigint") {
    if (!info.nullable) return { text: `${atom} !== 0n`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} !== null && ${atom} !== 0n`, kind: "and" };
    return { text: `(${raw} ?? 0n) !== 0n`, kind: "cmp" };
  }
  return undefined;
}

// Builds the falsy boolean test (for `!t` / `if (!t)`) for `operandIdx`.
function buildFalsy(
  src: string,
  nodes: Ref<NodeRec[]>,
  operandIdx: i64,
  info: Ref<TypeInfo>,
): { text: string; kind: ReplKind } | undefined {
  const r: Ref<NodeRec> = nodes[operandIdx as usize]!;
  const raw = src.slice(r.start as i64, r.end as i64);
  const atom = operandText(src, nodes, operandIdx);
  if (info.kind === "unknown") return undefined;
  if (info.kind === "null") return { text: "true", kind: "atom" };
  if (info.kind === "boolean") {
    if (info.nullable) return { text: `${atom} !== true`, kind: "cmp" };
    return { text: `!${atom}`, kind: "atom" };
  }
  if (info.kind === "object") {
    if (info.nullable) return { text: `${atom} === null`, kind: "cmp" };
    return undefined;
  }
  if (info.kind === "string") {
    if (!info.nullable) return { text: `${atom}.length === 0`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} === null || ${atom}.length === 0`, kind: "or" };
    return { text: `(${raw} ?? "").length === 0`, kind: "cmp" };
  }
  if (info.kind === "int") {
    if (!info.nullable) return { text: `${atom} === 0`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} === null || ${atom} === 0`, kind: "or" };
    return { text: `(${raw} ?? 0) === 0`, kind: "cmp" };
  }
  if (info.kind === "float") {
    if (!info.nullable) {
      if (r.repeatable)
        return {
          text: `${atom} === 0 || Number.isNaN(${raw})`,
          kind: "or",
        };
      return {
        text: `(() => { const _t = ${raw}; return _t === 0 || Number.isNaN(_t); })()`,
        kind: "atom",
      };
    }
    if (r.repeatable)
      return {
        text: `${atom} === null || ${atom} === 0 || Number.isNaN(${raw})`,
        kind: "or",
      };
    return {
      text: `(() => { const _t = ${raw}; return _t === null || _t === 0 || Number.isNaN(_t); })()`,
      kind: "atom",
    };
  }
  if (info.kind === "bigint") {
    if (!info.nullable) return { text: `${atom} === 0n`, kind: "cmp" };
    if (r.repeatable)
      return { text: `${atom} === null || ${atom} === 0n`, kind: "or" };
    return { text: `(${raw} ?? 0n) === 0n`, kind: "cmp" };
  }
  return undefined;
}

// Builds the arrow callback replacing `Boolean` in `.filter(Boolean)`.
function buildFilterCallback(info: Ref<TypeInfo>): string | undefined {
  if (info.kind === "unknown") return undefined;
  if (info.kind === "null") return "(x) => false";
  if (info.kind === "boolean")
    return info.nullable ? "(x) => x === true" : "(x) => x";
  if (info.kind === "object")
    return info.nullable ? "(x) => x !== null" : undefined;
  if (info.kind === "string")
    return info.nullable
      ? "(x) => x !== null && x.length > 0"
      : "(x) => x.length > 0";
  if (info.kind === "int")
    return info.nullable ? "(x) => x !== null && x !== 0" : "(x) => x !== 0";
  if (info.kind === "float")
    return info.nullable
      ? "(x) => x !== null && x !== 0 && !Number.isNaN(x)"
      : "(x) => x !== 0 && !Number.isNaN(x)";
  if (info.kind === "bigint")
    return info.nullable ? "(x) => x !== null && x !== 0n" : "(x) => x !== 0n";
  return undefined;
}

function canUseNullish(
  leftInfo: Ref<TypeInfo>,
  rightRec: Ref<NodeRec>,
): boolean {
  if (!leftInfo.nullable) return false;
  if (leftInfo.kind === "object" || leftInfo.kind === "null") return true;
  if (
    (leftInfo.kind === "int" || leftInfo.kind === "float") &&
    rightRec.isZeroNum
  )
    return true;
  if (leftInfo.kind === "string" && rightRec.isEmptyStr) return true;
  if (leftInfo.kind === "boolean" && rightRec.isFalseBool) return true;
  if (leftInfo.kind === "bigint" && rightRec.isZeroBigInt) return true;
  return false;
}

function fallbackCondOn(
  ident: string,
  info: Ref<TypeInfo>,
): string | undefined {
  if (info.kind === "string")
    return info.nullable
      ? `${ident} !== null && ${ident} !== ""`
      : `${ident} !== ""`;
  if (info.kind === "int")
    return info.nullable
      ? `${ident} !== null && ${ident} !== 0`
      : `${ident} !== 0`;
  if (info.kind === "float")
    return info.nullable
      ? `${ident} !== null && ${ident} !== 0 && !Number.isNaN(${ident})`
      : `${ident} !== 0 && !Number.isNaN(${ident})`;
  if (info.kind === "bigint")
    return info.nullable
      ? `${ident} !== null && ${ident} !== 0n`
      : `${ident} !== 0n`;
  if (info.kind === "boolean" && info.nullable) return `${ident} === true`;
  return undefined;
}

// Rewrites a value-context `x || d` expression into `x ?? d`, an explicit ternary, or a
// single-evaluation IIFE when `x` is not repeatable.
function buildFallback(
  src: string,
  nodes: Ref<NodeRec[]>,
  binIdx: i64,
  leftIdx: i64,
  rightIdx: i64,
  leftInfo: Ref<TypeInfo>,
): { text: string; kind: ReplKind } | undefined {
  const leftRec: Ref<NodeRec> = nodes[leftIdx as usize]!;
  const rightRec: Ref<NodeRec> = nodes[rightIdx as usize]!;
  const leftRaw = src.slice(leftRec.start as i64, leftRec.end as i64);
  const rightRaw = src.slice(rightRec.start as i64, rightRec.end as i64);
  const leftAtom = operandText(src, nodes, leftIdx);

  if (canUseNullish(leftInfo, rightRec)) {
    const rightText =
      rightRec.kind === "binary" &&
      (rightRec.op === "&&" || rightRec.op === "||")
        ? `(${rightRaw})`
        : rightRaw;
    const leftText =
      leftRec.kind === "binary" && (leftRec.op === "&&" || leftRec.op === "||")
        ? `(${leftRaw})`
        : leftRaw;
    return { text: `${leftText} ?? ${rightText}`, kind: "nullish" };
  }
  if (leftInfo.kind === "unknown") return undefined;
  if (leftInfo.kind === "object" && !leftInfo.nullable) return undefined;
  if (leftInfo.kind === "boolean" && leftInfo.nullable) {
    if (leftRec.repeatable)
      return {
        text: `${leftAtom} === true ? true : ${rightRaw}`,
        kind: "cond",
      };
    return {
      text: `(() => { const _t = ${leftRaw}; return _t === true ? true : ${rightRaw}; })()`,
      kind: "atom",
    };
  }
  if (leftRec.repeatable) {
    const cond = fallbackCondOn(leftAtom, leftInfo);
    if (cond === undefined) return undefined;
    return { text: `${cond} ? ${leftRaw} : ${rightRaw}`, kind: "cond" };
  }
  const cond = fallbackCondOn("_t", leftInfo);
  if (cond === undefined) return undefined;
  return {
    text: `(() => { const _t = ${leftRaw}; return ${cond} ? _t : ${rightRaw}; })()`,
    kind: "atom",
  };
}

// Replaces any `// @fish-edition ts-compat` directive with spaces of identical length so byte
// offsets stay identical while `analyze()` runs in native mode.
function checkableText(src: string): string {
  try {
    const d = directive(src);
    if (d !== undefined && d.edition === "ts-compat") {
      const pad = " ".repeat(d.end - d.start);
      return src.slice(0, d.start as i64) + pad + src.slice(d.end as i64);
    }
  } catch (_e) {}
  return src;
}

// Ensures the virtual path passed to `analyze` ends with `.fsh` so module loading treats it as a
// Fish module rather than refusing a `.ts` path.
function checkablePath(file: string): string {
  if (file.endsWith(".tsx")) return `${file.slice(0, -4)}.fsh`;
  if (file.endsWith(".mts")) return `${file.slice(0, -4)}.fsh`;
  if (file.endsWith(".ts")) return `${file.slice(0, -3)}.fsh`;
  return file;
}

function errorLeaves(e: Ref<CompileError>): CompileError[] {
  if (e.errors.length > 0) return e.errors.map((x) => x.clone());
  return [e.clone()];
}

// Probes the checker for the type of the element passed to `.filter(Boolean)` by temporarily
// substituting `(__fish_el) => !__fish_el` and reading the resulting `E0103` diagnostic.
function probeFilterElementType(
  checkText: string,
  checkFile: string,
  boolStart: usize,
  boolEnd: usize,
): TypeInfo | undefined {
  const probe = "(__fish_el) => !__fish_el";
  const bangOffset = boolStart + 15;
  const bangEnd = boolStart + probe.length;
  const probeText =
    checkText.slice(0, boolStart as i64) +
    probe +
    checkText.slice(boolEnd as i64);
  try {
    analyze(cachedSession(), probeText, checkFile);
    // No error on `!__fish_el`: the element type is already `boolean`.
    return { kind: "boolean", nullable: false };
  } catch (e) {
    if (!(e instanceof CompileError)) return undefined;
    const leaves = errorLeaves(e);
    for (const err of leaves) {
      const at = sourceOf(probeText, checkFile, err.start, e.sources);
      const file =
        at.file === checkFile
          ? checkFile
          : resolve(dirname(checkFile), at.file);
      if (file !== checkFile) continue;
      if (
        err.code === "E0103" &&
        err.key === "expr.operatorOperand" &&
        err.args.length >= 2 &&
        err.args[0] === "!" &&
        at.offset >= bangOffset &&
        at.offset < bangEnd
      ) {
        return classifyType(err.args[1]!);
      }
    }
    // Check whether any error landed inside the probe; if not, `!__fish_el` itself checked as
    // boolean and another unrelated error failed elsewhere in the file.
    for (const err of leaves) {
      const at = sourceOf(probeText, checkFile, err.start, e.sources);
      const file =
        at.file === checkFile
          ? checkFile
          : resolve(dirname(checkFile), at.file);
      if (file === checkFile && at.offset >= boolStart && at.offset < bangEnd)
        return undefined;
    }
    return { kind: "boolean", nullable: false };
  }
}

// Probes the checker for the type of `expr` at `(start, end)` by wrapping it in `!(...)` and
// reading the resulting `E0103` diagnostic on `!`.
function probeExprType(
  checkText: string,
  checkFile: string,
  start: usize,
  end: usize,
): TypeInfo | undefined {
  const inner = checkText.slice(start as i64, end as i64);
  const probe = `!(${inner})`;
  const probeEnd = start + probe.length;
  const probeText =
    checkText.slice(0, start as i64) + probe + checkText.slice(end as i64);
  try {
    analyze(cachedSession(), probeText, checkFile);
    return { kind: "boolean", nullable: false };
  } catch (e) {
    if (!(e instanceof CompileError)) return undefined;
    const leaves = errorLeaves(e);
    for (const err of leaves) {
      const at = sourceOf(probeText, checkFile, err.start, e.sources);
      const file =
        at.file === checkFile
          ? checkFile
          : resolve(dirname(checkFile), at.file);
      if (file !== checkFile) continue;
      if (
        err.code === "E0103" &&
        err.key === "expr.operatorOperand" &&
        err.args.length >= 2 &&
        err.args[0] === "!" &&
        at.offset === start &&
        at.offset < probeEnd
      ) {
        return classifyType(err.args[1]!);
      }
    }
    return undefined;
  }
}

// Walks up from an error inside `right` of `a && b` in a boolean context to find the enclosing
// `&&` whose `left` is a non-comparison truthiness guard (e.g. `if (a && a.active)`).
function enclosingUnguardedAndLeft(
  nodes: Ref<NodeRec[]>,
  offset: usize,
): { binIdx: i64; leftIdx: i64 } | undefined {
  let best: i64 = -1;
  let bestLen: usize = 0;
  for (let i: usize = 0; i < nodes.length; i++) {
    const r: Ref<NodeRec> = nodes[i]!;
    if (r.of !== "expr" || offset < r.start || offset >= r.end) continue;
    const len = r.end - r.start;
    if (best < 0 || len < bestLen) {
      best = i as i64;
      bestLen = len;
    }
  }
  let cur = best;
  while (cur >= 0) {
    const r: Ref<NodeRec> = nodes[cur as usize]!;
    const pIdx = r.parent;
    if (pIdx < 0) break;
    const p: Ref<NodeRec> = nodes[pIdx as usize]!;
    if (
      p.of === "expr" &&
      p.kind === "binary" &&
      p.op === "&&" &&
      r.slot === "right" &&
      p.left >= 0 &&
      isBooleanContext(nodes, pIdx)
    ) {
      const l: Ref<NodeRec> = nodes[p.left as usize]!;
      const alreadyBool =
        l.kind === "bool" ||
        (l.kind === "binary" &&
          (l.op === "===" ||
            l.op === "!==" ||
            l.op === "<" ||
            l.op === "<=" ||
            l.op === ">" ||
            l.op === ">=" ||
            l.op === "instanceof" ||
            l.op === "in" ||
            l.op === "&&" ||
            l.op === "||"));
      if (!alreadyBool) return { binIdx: pIdx, leftIdx: p.left };
    }
    cur = pIdx;
  }
  return undefined;
}

// Extends `unaryEnd` past any closing `)` matching grouping `(` between `unaryStart` and
// `operandStart` (for example `!(a + b)`, where the parser ends the unary span at `b`).
function unaryReplaceEnd(
  src: string,
  unaryStart: usize,
  operandStart: usize,
  operandEnd: usize,
  unaryEnd: usize,
): usize {
  let openCount: i64 = 0;
  for (let i = unaryStart; i < operandStart; i++) {
    if (src.charAt(i as i64) === "(") openCount++;
  }
  let end = unaryEnd;
  for (let i = operandEnd; i < unaryEnd; i++) {
    if (src.charAt(i as i64) === ")") openCount--;
  }
  while (openCount > 0 && end < src.length) {
    let j = end;
    while (j < src.length && /\s/.test(src.charAt(j as i64))) j++;
    if (j < src.length && src.charAt(j as i64) === ")") {
      end = j + 1;
      openCount--;
    } else {
      break;
    }
  }
  return end;
}

// Plans a single truthiness edit for `err` (whose span in `src` is `[start, end)`), or undefined
// when `err` is not a truthiness diagnostic.
function planForError(
  src: string,
  checkText: string,
  checkFile: string,
  nodes: Ref<NodeRec[]>,
  err: Ref<CompileError>,
  start: usize,
  end: usize,
): PlannedEdit | undefined {
  // 1. Condition must be boolean: `if (t)`, `while (t)`, `do ... while (t)`, `for (; t; )`, `t ? a : b`
  if (
    err.code === "E0102" &&
    (err.key === "expr.conditionOption" ||
      err.key === "expr.conditionBoolean") &&
    err.args.length >= 1
  ) {
    const idx = findExprAt(nodes, start, end);
    if (idx < 0) return undefined;
    const info = classifyType(err.args[0]!);
    const built = buildTruthy(src, nodes, idx, info);
    if (built === undefined) return undefined;
    const r: Ref<NodeRec> = nodes[idx as usize]!;
    const wrapped = wrapIfNeeded(
      src,
      nodes,
      r.start,
      r.end,
      r.parent,
      r.slot,
      built.text,
      built.kind,
    );
    return { start: r.start, end: r.end, text: wrapped, shown: wrapped };
  }

  // 2. Unary `!t` or `!!t`: `E0103` `expr.operatorOperand` with `args[0] === "!"`
  if (
    err.code === "E0103" &&
    err.key === "expr.operatorOperand" &&
    err.args.length >= 2 &&
    err.args[0] === "!"
  ) {
    const idx = findExprAt(nodes, start, end);
    if (idx < 0) return undefined;
    const r: Ref<NodeRec> = nodes[idx as usize]!;
    if (r.kind !== "unary" || r.op !== "!" || r.operand < 0) return undefined;
    const info = classifyType(err.args[1]!);
    const opRec: Ref<NodeRec> = nodes[r.operand as usize]!;
    // Double negation `!!t`: rewrite the outer `!!t` directly to the truthy test.
    if (r.parent >= 0) {
      const p: Ref<NodeRec> = nodes[r.parent as usize]!;
      if (p.of === "expr" && p.kind === "unary" && p.op === "!") {
        const built = buildTruthy(src, nodes, r.operand, info);
        if (built === undefined) return undefined;
        const repEnd = unaryReplaceEnd(
          src,
          p.start,
          opRec.start,
          opRec.end,
          p.end,
        );
        const wrapped = wrapIfNeeded(
          src,
          nodes,
          p.start,
          repEnd,
          p.parent,
          p.slot,
          built.text,
          built.kind,
        );
        return { start: p.start, end: repEnd, text: wrapped, shown: wrapped };
      }
    }
    const built = buildFalsy(src, nodes, r.operand, info);
    if (built === undefined) return undefined;
    const repEnd = unaryReplaceEnd(src, r.start, opRec.start, opRec.end, r.end);
    const wrapped = wrapIfNeeded(
      src,
      nodes,
      r.start,
      repEnd,
      r.parent,
      r.slot,
      built.text,
      built.kind,
    );
    return { start: r.start, end: repEnd, text: wrapped, shown: wrapped };
  }

  // 3. `.filter(Boolean)` (or any callback passing `Boolean`): `E0506`
  if (err.code === "E0506" && err.message.includes("'Boolean' as a callback")) {
    const idx = findExprAt(nodes, start, end);
    if (idx < 0) return undefined;
    const r: Ref<NodeRec> = nodes[idx as usize]!;
    if (r.kind !== "ident" || r.name !== "Boolean") return undefined;
    const elemInfo = probeFilterElementType(
      checkText,
      checkFile,
      r.start,
      r.end,
    );
    if (elemInfo === undefined) return undefined;
    const cb = buildFilterCallback(elemInfo);
    if (cb === undefined) return undefined;
    return { start: r.start, end: r.end, text: cb, shown: cb };
  }

  // 4. `x || d` or `a && b`: `E0103` `operators.operands`
  if (
    err.code === "E0103" &&
    err.key === "operators.operands" &&
    err.args.length >= 3 &&
    (err.args[0] === "||" || err.args[0] === "&&")
  ) {
    const idx = findExprAt(nodes, start, end);
    if (idx < 0) return undefined;
    const r: Ref<NodeRec> = nodes[idx as usize]!;
    if (r.kind !== "binary" || r.left < 0 || r.right < 0) return undefined;
    const op = err.args[0]!;
    const leftStr = err.args[1]!;
    const rightStr = err.args[2]!;
    const leftInfo = classifyType(leftStr);
    const rightInfo = classifyType(rightStr);
    const inBool =
      isBooleanContext(nodes, idx) || (rightStr === "boolean" && op === "&&");
    if (op === "&&") {
      if (!inBool) return undefined;
      const lRec: Ref<NodeRec> = nodes[r.left as usize]!;
      const rRec: Ref<NodeRec> = nodes[r.right as usize]!;
      const lRaw = src.slice(lRec.start as i64, lRec.end as i64);
      const rRaw = src.slice(rRec.start as i64, rRec.end as i64);
      let lOut = lRaw;
      let rOut = rRaw;
      let changed = false;
      if (leftStr !== "boolean") {
        const built = buildTruthy(src, nodes, r.left, leftInfo);
        if (built === undefined) return undefined;
        lOut = wrapIfNeeded(
          src,
          nodes,
          lRec.start,
          lRec.end,
          idx,
          "left",
          built.text,
          built.kind,
        );
        changed = true;
      }
      if (rightStr !== "boolean") {
        const built = buildTruthy(src, nodes, r.right, rightInfo);
        if (built === undefined) return undefined;
        rOut = wrapIfNeeded(
          src,
          nodes,
          rRec.start,
          rRec.end,
          idx,
          "right",
          built.text,
          built.kind,
        );
        changed = true;
      }
      if (!changed) return undefined;
      const combined = `${lOut} && ${rOut}`;
      const wrapped = wrapIfNeeded(
        src,
        nodes,
        r.start,
        r.end,
        r.parent,
        r.slot,
        combined,
        "and",
      );
      return { start: r.start, end: r.end, text: wrapped, shown: wrapped };
    }
    // `op === "||"`
    if (inBool) {
      const lRec: Ref<NodeRec> = nodes[r.left as usize]!;
      const rRec: Ref<NodeRec> = nodes[r.right as usize]!;
      const lRaw = src.slice(lRec.start as i64, lRec.end as i64);
      const rRaw = src.slice(rRec.start as i64, rRec.end as i64);
      let lOut = lRaw;
      let rOut = rRaw;
      let changed = false;
      if (leftStr !== "boolean") {
        const built = buildTruthy(src, nodes, r.left, leftInfo);
        if (built === undefined) return undefined;
        lOut = wrapIfNeeded(
          src,
          nodes,
          lRec.start,
          lRec.end,
          idx,
          "left",
          built.text,
          built.kind,
        );
        changed = true;
      }
      if (rightStr !== "boolean") {
        const built = buildTruthy(src, nodes, r.right, rightInfo);
        if (built === undefined) return undefined;
        rOut = wrapIfNeeded(
          src,
          nodes,
          rRec.start,
          rRec.end,
          idx,
          "right",
          built.text,
          built.kind,
        );
        changed = true;
      }
      if (!changed) return undefined;
      const combined = `${lOut} || ${rOut}`;
      const wrapped = wrapIfNeeded(
        src,
        nodes,
        r.start,
        r.end,
        r.parent,
        r.slot,
        combined,
        "or",
      );
      return { start: r.start, end: r.end, text: wrapped, shown: wrapped };
    }
    const built = buildFallback(src, nodes, idx, r.left, r.right, leftInfo);
    if (built === undefined) return undefined;
    const wrapped = wrapIfNeeded(
      src,
      nodes,
      r.start,
      r.end,
      r.parent,
      r.slot,
      built.text,
      built.kind,
    );
    return { start: r.start, end: r.end, text: wrapped, shown: wrapped };
  }

  // 5. `if (a && a.prop)` where `a` is an Option and the right side hits `E0502`/`E0108` before
  // `&&` reports `E0103`.
  if (err.code === "E0502" || err.code === "E0108") {
    const found = enclosingUnguardedAndLeft(nodes, start);
    if (found === undefined) return undefined;
    const lRec: Ref<NodeRec> = nodes[found.leftIdx as usize]!;
    const leftInfo = probeExprType(checkText, checkFile, lRec.start, lRec.end);
    if (
      leftInfo === undefined ||
      (leftInfo.kind === "boolean" && !leftInfo.nullable)
    )
      return undefined;
    const built = buildTruthy(src, nodes, found.leftIdx, leftInfo);
    if (built === undefined) return undefined;
    const wrapped = wrapIfNeeded(
      src,
      nodes,
      lRec.start,
      lRec.end,
      found.binIdx,
      "left",
      built.text,
      built.kind,
    );
    return { start: lRec.start, end: lRec.end, text: wrapped, shown: wrapped };
  }

  return undefined;
}

function scanTruthinessNode(n: AnyNode, found: Mut<{ hit: boolean }>): void {
  if (found.hit) return;
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    if (
      s.kind === "if" ||
      s.kind === "while" ||
      s.kind === "doWhile" ||
      (s.kind === "for" && s.test !== undefined)
    ) {
      found.hit = true;
      return;
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (
      e.kind === "conditional" ||
      (e.kind === "unary" && e.op === "!") ||
      (e.kind === "binary" && (e.op === "||" || e.op === "&&")) ||
      (e.kind === "ident" && e.name === "Boolean")
    ) {
      found.hit = true;
      return;
    }
  }
  forEachChild(n, (c) => scanTruthinessNode(c, found));
}

// Fast syntactic pre-check so files with no truthiness-capable constructs skip `analyze`.
function mayHaveTruthiness(program: Ref<Stmt[]>): boolean {
  let state = { hit: false };
  for (const s of program) scanTruthinessNode({ of: "stmt", node: s }, state);
  return state.hit;
}

function applyPlanned(
  src: string,
  planned: Ref<PlannedEdit[]>,
): { text: string; count: usize } {
  let sorted: PlannedEdit[] = [];
  for (const p of planned)
    sorted.push({ start: p.start, end: p.end, text: p.text, shown: p.shown });
  sorted.sort((a, b) =>
    a.start !== b.start
      ? a.start < b.start
        ? -1
        : 1
      : a.end > b.end
        ? -1
        : a.end < b.end
          ? 1
          : 0,
  );
  // Keep non-overlapping edits (preferring outermost when nested, e.g. `!!t` over `!t`).
  let taken: PlannedEdit[] = [];
  let lastEnd: usize = 0;
  for (const e of sorted) {
    if (taken.length > 0 && e.start < lastEnd) continue;
    taken.push({ start: e.start, end: e.end, text: e.text, shown: e.shown });
    lastEnd = e.end;
  }
  if (taken.length === 0) return { text: src, count: 0 };
  let parts: string[] = [];
  let cursor: usize = 0;
  for (const e of taken) {
    if (e.start > cursor) parts.push(src.slice(cursor as i64, e.start as i64));
    parts.push(e.text);
    cursor = e.end;
  }
  if (cursor < src.length) parts.push(src.slice(cursor as i64));
  return { text: parts.join(""), count: taken.length };
}

function parsesClean(text: string): boolean {
  try {
    let ids: Ids = { last: 0 };
    parse(text, ids);
    return true;
  } catch (_e) {
    return false;
  }
}

function collectPlannedForFile(
  src: string,
  file: string,
  respectSuppressions: boolean = true,
): PlannedEdit[] {
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parseWithComments(src, ids).program;
  } catch (_e) {
    return [];
  }
  if (!mayHaveTruthiness(program)) return [];
  const checkText = checkableText(src);
  const checkFile = checkablePath(resolve(file));
  let caught: CompileError | undefined = undefined;
  try {
    analyze(cachedSession(), checkText, checkFile);
    return [];
  } catch (e) {
    if (e instanceof CompileError) caught = e;
    else return [];
  }
  const nodes = buildIndex(program);
  const leaves = errorLeaves(caught!);
  let planned: PlannedEdit[] = [];
  for (const err of leaves) {
    const at = sourceOf(checkText, checkFile, err.start, caught!.sources);
    const errFile =
      at.file === checkFile ? checkFile : resolve(dirname(checkFile), at.file);
    if (errFile !== checkFile) continue;
    const spanLen = err.end >= err.start ? err.end - err.start : 0;
    const edit = planForError(
      src,
      checkText,
      checkFile,
      nodes,
      err,
      at.offset,
      at.offset + spanLen,
    );
    if (edit !== undefined) planned.push(edit);
  }
  if (!respectSuppressions || planned.length === 0) return planned;
  let sups = commentSuppressions(src, 0);
  let allows = allowsOf(program, "allow");
  allows.reverse();
  while (allows.length > 0) sups.push(allows.pop()!);
  if (sups.length === 0) return planned;
  let hits: Hit[] = [];
  for (const p of planned)
    hits.push({
      rule: "A16",
      action: "auto",
      start: p.start,
      end: p.end,
      edits: [{ start: p.start, end: p.end, text: p.text }],
      args: [p.shown],
    });
  const kept = suppressed(
    hits,
    (h) => h.rule,
    sups,
    (n) => n === "A16",
  ).kept;
  let filtered: PlannedEdit[] = [];
  for (const h of kept) {
    const e: Ref<Edit> = h.edits![0]!;
    filtered.push({
      start: e.start,
      end: e.end,
      text: e.text,
      shown: h.args![0]!,
    });
  }
  return filtered;
}

// Rewrites all checker-diagnosed truthiness expressions in `src` (for `file`) in rounds until
// none remain or the round limit is reached.
export function rewriteTruthinessInText(
  src: string,
  file: string,
  respectSuppressions: boolean = true,
): TruthinessResult {
  let text = src;
  let fixed: usize = 0;
  for (let round: usize = 0; round < MAX_ROUNDS; round++) {
    const planned = collectPlannedForFile(text, file, respectSuppressions);
    if (planned.length === 0) break;
    const applied = applyPlanned(text, planned);
    if (applied.count === 0 || applied.text === text) break;
    if (!parsesClean(applied.text)) break;
    text = applied.text;
    fixed += applied.count;
  }
  return { text, fixed };
}

// Returns `A16` lint hits for truthiness expressions in `src`, for `fishc lint` reporting.
export function truthinessHits(src: string, file: string): Hit[] {
  const planned = collectPlannedForFile(src, file, false);
  let out: Hit[] = [];
  for (const p of planned) {
    out.push({
      rule: "A16",
      action: "auto",
      start: p.start,
      end: p.end,
      edits: [{ start: p.start, end: p.end, text: p.text }],
      key: "migrate.truthiness",
      args: [p.shown],
      message: message("migrate.truthiness", [p.shown]),
    });
  }
  return out;
}

// One truthiness-rewriting step for `fishc port`'s `settle` loop from an already-caught
// `CompileError`: rewrites any truthiness errors in whichever ported file owns them, and updates
// `texts`. Returns `{ file, text, fixed }` if progress was made, or `undefined` when no
// truthiness rewrites apply.
export function truthinessStepFromError(
  entry: string,
  caught: Ref<CompileError>,
  texts: Mut<Map<string, string>>,
): { file: string; text: string; fixed: usize } | undefined {
  const entryText = texts.get(entry);
  if (entryText === undefined) return undefined;
  const leaves = errorLeaves(caught);

  // Group errors by owning file in `texts`.
  let byFile = new Map<
    string,
    { err: CompileError; start: usize; end: usize }[]
  >();
  for (const err of leaves) {
    const at = sourceOf(entryText!, entry, err.start, caught.sources);
    const errFile =
      at.file === entry ? entry : resolve(dirname(entry), at.file);
    if (!texts.has(errFile)) continue;
    const spanLen = err.end >= err.start ? err.end - err.start : 0;
    let list = byFile.get(errFile) ?? [];
    list.push({ err: err.clone(), start: at.offset, end: at.offset + spanLen });
    byFile.set(errFile, list);
  }

  for (const [ownerFile, items] of byFile) {
    const ownerText = texts.get(ownerFile)!;
    let ids: Ids = { last: 0 };
    let program: Stmt[] = [];
    try {
      program = parseWithComments(ownerText, ids).program;
    } catch (_e) {
      continue;
    }
    const nodes = buildIndex(program);
    let planned: PlannedEdit[] = [];
    for (const item of items) {
      const edit = planForError(
        ownerText,
        ownerText,
        ownerFile,
        nodes,
        item.err,
        item.start,
        item.end,
      );
      if (edit !== undefined) planned.push(edit);
    }
    if (planned.length === 0) continue;
    const applied = applyPlanned(ownerText, planned);
    if (applied.count === 0 || applied.text === ownerText) continue;
    if (!parsesClean(applied.text)) continue;
    texts.set(ownerFile, applied.text);
    return { file: ownerFile, text: applied.text, fixed: applied.count };
  }
  return undefined;
}
