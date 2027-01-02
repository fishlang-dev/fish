import { existsSync, readFileSync, statSync } from "std:fs";
import { CompileError, formatError, locate, type Note } from "./diag.fsh";
import { forEachChild, type AnyNode, type Ids } from "./nodes.fsh";
import {
  parse,
  parseRecovering,
  type ClassMember,
  type Expr,
  type ObjectProp,
  type Param,
  type Pattern,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { sources } from "./sources.fsh";

// Ownership and aliasing lint for plain TypeScript (`fishc lint --ownership`).
//
// Operates directly on the parsed AST (with statement-level recovery for TS-only
// constructs) so unported `.ts` and `.tsx` files are analyzed without requiring
// Fish type-checking to succeed first. Reports three classes of ownership hazards:
//   W0029: aliased mutation (a value changed through two names)
//   W0030: use after handoff / transfer (used after close/dispose/transfer/send,
//          or mutated after being stored into a container or returned)
//   W0031: mutating a collection while iterating over it

export type OwnershipNote = {
  message: string;
  start: usize;
  end: usize;
};

export type OwnershipHit = {
  code: string;
  kind: "aliased-mutation" | "use-after-handoff" | "mutate-during-iteration";
  message: string;
  start: usize;
  end: usize;
  note?: OwnershipNote;
};

export type OwnershipReport = {
  file: string;
  src: string;
  hits: OwnershipHit[];
  parseErrors: usize;
};

const BUILTIN_PRIMITIVES = new Set([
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
  "usize",
  "isize",
  "bool",
]);

const PRIMITIVE_CONSTANTS = new Set(["undefined", "NaN", "Infinity"]);

const PRIMITIVE_CALLS = new Set([
  "Number",
  "String",
  "Boolean",
  "BigInt",
  "Symbol",
  "parseInt",
  "parseFloat",
  "isNaN",
  "isFinite",
  "encodeURI",
  "encodeURIComponent",
  "decodeURI",
  "decodeURIComponent",
]);

const PRIMITIVE_PROPS = new Set(["length", "size", "byteLength", "byteOffset"]);

const MUTATING_METHODS = new Set([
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
  "append",
  "write",
]);

const COPY_METHODS = new Set([
  "slice",
  "concat",
  "map",
  "filter",
  "flat",
  "flatMap",
  "toSorted",
  "toReversed",
  "toSpliced",
  "with",
  "clone",
  "toArray",
]);

const ITERATING_METHODS = new Set([
  "forEach",
  "map",
  "filter",
  "some",
  "every",
  "find",
  "findIndex",
  "flatMap",
  "reduce",
  "reduceRight",
]);

const RECEIVER_HANDOFF_METHODS = new Set([
  "close",
  "dispose",
  "destroy",
  "release",
  "transfer",
  "transferToFixedLength",
  "free",
]);

const ARG_HANDOFF_FUNCTIONS = new Set([
  "close",
  "dispose",
  "destroy",
  "release",
  "transfer",
  "free",
  "send",
]);

const CONTAINER_STORE_METHODS = new Set(["push", "unshift", "add", "set"]);

type Binding = {
  id: usize;
  name: string;
  isPrimitive: boolean;
  groupId: usize;
  aliasStart: usize;
  aliasEnd: usize;
  aliasSource: string;
  hasAlias: boolean;
};

type GroupEvent = {
  kind: "read" | "mutate";
  bindingId: usize;
  name: string;
  start: usize;
  end: usize;
  aliasStart: usize;
  aliasEnd: usize;
  aliasSource: string;
  hasAlias: boolean;
  inLoop: boolean;
  isClosureCall: boolean;
  closureDefStart: usize;
  closureDefEnd: usize;
};

type HandoffInfo = {
  kind: "closed" | "transferred" | "sent" | "stored";
  action: string;
  start: usize;
  end: usize;
  onlyMutate: boolean;
};

type IterLoop = {
  groupId: usize;
  name: string;
  start: usize;
  end: usize;
};

type FlowState = {
  // Variable name -> Binding id in ctx.bindings.
  env: Map<string, usize>;
  // Group id -> active handoff info (for receiver/arg close/transfer/send/store).
  handoffs: Map<usize, HandoffInfo>;
  // Whether this control-flow path has already exited (return/throw/break/continue).
  terminated: boolean;
  // Non-primitive variable name returned on this path (for try/finally tracking).
  returnedGroup?: usize;
  returnedStart: usize;
  returnedEnd: usize;
};

type AnalysisCtx = {
  primitiveTypes: Set<string>;
  mutatingParams: Map<string, Set<usize>>;
  bindings: Binding[];
  nextGroup: usize;
  groupEvents: Map<usize, GroupEvent[]>;
  iterating: IterLoop[];
  loopDepth: usize;
  hits: OwnershipHit[];
  // Closures stored in variables that mutate an outer group: varName -> closure info.
  closureMutates: Map<
    string,
    { groups: usize[]; defStart: usize; defEnd: usize }
  >;
};

function cloneState(s: Ref<FlowState>): FlowState {
  let env = new Map<string, usize>();
  for (const [k, v] of s.env) env.set(k, v);
  let handoffs = new Map<usize, HandoffInfo>();
  for (const [k, v] of s.handoffs) handoffs.set(k, { ...v });
  if (s.returnedGroup !== undefined) {
    return {
      env,
      handoffs,
      terminated: s.terminated,
      returnedGroup: s.returnedGroup!,
      returnedStart: s.returnedStart,
      returnedEnd: s.returnedEnd,
    };
  }
  return {
    env,
    handoffs,
    terminated: s.terminated,
    returnedStart: s.returnedStart,
    returnedEnd: s.returnedEnd,
  };
}

function mergeStates(a: Ref<FlowState>, b: Ref<FlowState>): FlowState {
  if (a.terminated && !b.terminated) return cloneState(b);
  if (b.terminated && !a.terminated) return cloneState(a);
  if (a.terminated && b.terminated) return cloneState(a);
  let out = cloneState(a);
  for (const [k, v] of b.handoffs) {
    if (!out.handoffs.has(k)) out.handoffs.set(k, { ...v });
  }
  return out;
}

function unwrapExpr(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "as" || e.kind === "satisfies") return unwrapExpr(e.expr);
  if (e.kind === "assertion") return unwrapExpr(e.expr);
  if (e.kind === "nonNull") return unwrapExpr(e.expr);
  return e;
}

function isPrimitiveTypeNode(
  t: Ref<TypeNode>,
  primitiveTypes: Ref<Set<string>>,
): boolean {
  if (t.kind === "ref") return primitiveTypes.has(t.name);
  if (t.kind === "literal" || t.kind === "template") return true;
  if (t.kind === "union")
    return (
      t.types.length > 0 &&
      t.types.every((m) => isPrimitiveTypeNode(m, primitiveTypes))
    );
  return false;
}

function collectPrimitiveTypes(program: Ref<Stmt[]>): Set<string> {
  let prim = new Set<string>();
  for (const p of BUILTIN_PRIMITIVES) prim.add(p);
  // First pass: enums are always value types.
  for (const st of program) {
    const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (inner.kind === "enum") prim.add(inner.name);
  }
  // Second pass: type aliases to primitive types (two iterations handle aliases of aliases).
  for (let round: usize = 0; round < 2; round++) {
    for (const st of program) {
      const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
      if (
        inner.kind === "typeAlias" &&
        isPrimitiveTypeNode(inner.type, prim)
      ) {
        prim.add(inner.name);
      }
    }
  }
  return prim;
}

function rootIdentName(e: Ref<Expr>): string | undefined {
  const u = unwrapExpr(e);
  if (u.kind === "ident") return u.name;
  if (u.kind === "member") return rootIdentName(u.object);
  if (u.kind === "index") return rootIdentName(u.object);
  return undefined;
}

function collectParamNames(params: Ref<Param[]>): [string, usize][] {
  let out: [string, usize][] = [];
  for (let i: usize = 0; i < params.length; i++) {
    const p: Ref<Param> = params[i]!;
    if (p.pattern.kind === "ident") out.push([p.pattern.name, i]);
  }
  return out;
}

function scanMutatedParamsInNode(
  n: AnyNode,
  paramMap: Ref<Map<string, usize>>,
  mutated: Mut<Set<usize>>,
): void {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "assign" && e.target.kind !== "ident") {
      const root = rootIdentName(e.target);
      if (root !== undefined) {
        const idx = paramMap.get(root!);
        if (idx !== undefined) mutated.add(idx!);
      }
    } else if (e.kind === "update" && e.operand.kind !== "ident") {
      const root = rootIdentName(e.operand);
      if (root !== undefined) {
        const idx = paramMap.get(root!);
        if (idx !== undefined) mutated.add(idx!);
      }
    } else if (e.kind === "unary" && e.op === "delete") {
      const root = rootIdentName(e.operand);
      if (root !== undefined) {
        const idx = paramMap.get(root!);
        if (idx !== undefined) mutated.add(idx!);
      }
    } else if (e.kind === "call") {
      const callee = unwrapExpr(e.callee);
      if (callee.kind === "member" && MUTATING_METHODS.has(callee.name)) {
        const root = rootIdentName(callee.object);
        if (root !== undefined) {
          const idx = paramMap.get(root!);
          if (idx !== undefined) mutated.add(idx!);
        }
      } else if (
        callee.kind === "member" &&
        callee.name === "assign" &&
        callee.object.kind === "ident" &&
        callee.object.name === "Object" &&
        e.args.length > 0
      ) {
        const root = rootIdentName(e.args[0]!);
        if (root !== undefined) {
          const idx = paramMap.get(root!);
          if (idx !== undefined) mutated.add(idx!);
        }
      }
    }
  }
  forEachChild(n, (c) => scanMutatedParamsInNode(c, paramMap, mutated));
}

function recordMutatingFunction(
  name: string,
  params: Ref<Param[]>,
  body: AnyNode,
  out: Mut<Map<string, Set<usize>>>,
): void {
  const names = collectParamNames(params);
  if (names.length === 0) return;
  let paramMap = new Map<string, usize>();
  for (const [pn, idx] of names) paramMap.set(pn, idx);
  let mutated = new Set<usize>();
  scanMutatedParamsInNode(body, paramMap, mutated);
  if (mutated.size > 0) out.set(name, mutated);
}

function visitMutatingFunctions(
  n: AnyNode,
  out: Mut<Map<string, Set<usize>>>,
): void {
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "function" && st.body !== undefined && st.name !== "") {
      recordMutatingFunction(st.name, st.params, { of: "stmts", node: st.body! }, out);
    }
  } else if (n.of === "declarator") {
    const d = n.node;
    if (d.target.kind === "ident" && d.init !== undefined) {
      const init: Ref<Expr> = d.init!;
      if (init.kind === "function") {
        recordMutatingFunction(
          d.target.name,
          init.params,
          { of: "stmts", node: init.body },
          out,
        );
      } else if (init.kind === "arrow") {
        if (Array.isArray(init.body)) {
          recordMutatingFunction(
            d.target.name,
            init.params,
            { of: "stmts", node: init.body },
            out,
          );
        } else {
          recordMutatingFunction(
            d.target.name,
            init.params,
            { of: "expr", node: init.body },
            out,
          );
        }
      }
    }
  }
  forEachChild(n, (c) => visitMutatingFunctions(c, out));
}

function collectMutatingFunctions(program: Ref<Stmt[]>): Map<string, Set<usize>> {
  let out = new Map<string, Set<usize>>();
  visitMutatingFunctions({ of: "stmts", node: program }, out);
  return out;
}

function isPrimitiveExpr(
  e: Ref<Expr>,
  ctx: Ref<AnalysisCtx>,
  state: Ref<FlowState>,
): boolean {
  const u = unwrapExpr(e);
  if (
    u.kind === "int" ||
    u.kind === "float" ||
    u.kind === "bigint" ||
    u.kind === "null" ||
    u.kind === "bool" ||
    u.kind === "string" ||
    u.kind === "template" ||
    u.kind === "regex" ||
    u.kind === "unary" ||
    u.kind === "update"
  ) {
    return true;
  }
  if (u.kind === "ident") {
    if (PRIMITIVE_CONSTANTS.has(u.name)) return true;
    const bid = state.env.get(u.name);
    if (bid !== undefined) return ctx.bindings[bid!]!.isPrimitive;
    return false;
  }
  if (u.kind === "binary") {
    if (u.op === "&&" || u.op === "||" || u.op === "??") {
      return (
        isPrimitiveExpr(u.left, ctx, state) &&
        isPrimitiveExpr(u.right, ctx, state)
      );
    }
    return true;
  }
  if (u.kind === "member") {
    if (PRIMITIVE_PROPS.has(u.name)) return true;
    return false;
  }
  if (u.kind === "call") {
    const callee = unwrapExpr(u.callee);
    if (callee.kind === "ident" && PRIMITIVE_CALLS.has(callee.name)) {
      return true;
    }
    if (callee.kind === "member") {
      const obj = unwrapExpr(callee.object);
      if (obj.kind === "ident") {
        if (obj.name === "Math") return true;
        if (obj.name === "JSON" && callee.name === "stringify") return true;
        if (
          obj.name === "Date" &&
          (callee.name === "now" || callee.name === "parse")
        ) {
          return true;
        }
        if (obj.name === "Array" && callee.name === "isArray") return true;
        if (obj.name === "Number" || obj.name === "Object") {
          if (callee.name === "is" || callee.name === "hasOwn") return true;
        }
      }
    }
  }
  return false;
}

function isFreshCopyExpr(e: Ref<Expr>): boolean {
  const u = unwrapExpr(e);
  if (u.kind === "array" || u.kind === "object" || u.kind === "new") {
    return true;
  }
  if (u.kind === "call") {
    const callee = unwrapExpr(u.callee);
    if (callee.kind === "ident" && callee.name === "structuredClone") {
      return true;
    }
    if (callee.kind === "member") {
      if (COPY_METHODS.has(callee.name)) return true;
      const obj = unwrapExpr(callee.object);
      if (obj.kind === "ident") {
        if (obj.name === "Array" && callee.name === "from") return true;
        if (obj.name === "JSON" && callee.name === "parse") return true;
        if (
          obj.name === "Object" &&
          (callee.name === "keys" ||
            callee.name === "values" ||
            callee.name === "entries" ||
            callee.name === "fromEntries")
        ) {
          return true;
        }
        if (
          obj.name === "Object" &&
          callee.name === "assign" &&
          u.args.length > 0 &&
          unwrapExpr(u.args[0]!).kind === "object"
        ) {
          return true;
        }
      }
    }
  }
  return false;
}

function newBinding(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  name: string,
  isPrimitive: boolean,
): usize {
  const id = ctx.bindings.length;
  const groupId = ctx.nextGroup;
  ctx.nextGroup++;
  ctx.bindings.push({
    id,
    name,
    isPrimitive,
    groupId,
    aliasStart: 0,
    aliasEnd: 0,
    aliasSource: "",
    hasAlias: false,
  });
  state.env.set(name, id);
  return id;
}

function aliasBinding(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  name: string,
  sourceId: usize,
  aliasStart: usize,
  aliasEnd: usize,
): usize {
  const srcName = ctx.bindings[sourceId]!.name;
  const groupId = ctx.bindings[sourceId]!.groupId;
  const id = ctx.bindings.length;
  ctx.bindings.push({
    id,
    name,
    isPrimitive: false,
    groupId,
    aliasStart,
    aliasEnd,
    aliasSource: srcName,
    hasAlias: true,
  });
  state.env.set(name, id);
  return id;
}

function recordGroupEvent(
  ctx: Mut<AnalysisCtx>,
  bindingId: usize,
  kind: "read" | "mutate",
  start: usize,
  end: usize,
): void {
  const b: Ref<Binding> = ctx.bindings[bindingId]!;
  if (b.isPrimitive) return;
  const ev: GroupEvent = {
    kind,
    bindingId: b.id,
    name: b.name,
    start,
    end,
    aliasStart: b.aliasStart,
    aliasEnd: b.aliasEnd,
    aliasSource: b.aliasSource,
    hasAlias: b.hasAlias,
    inLoop: ctx.loopDepth > 0,
    isClosureCall: false,
    closureDefStart: 0,
    closureDefEnd: 0,
  };
  const existing = ctx.groupEvents.get(b.groupId);
  if (existing === undefined) {
    ctx.groupEvents.set(b.groupId, [ev]);
  } else {
    let list = existing!.clone();
    list.push(ev);
    ctx.groupEvents.set(b.groupId, list);
  }
}

function checkHandoffUse(
  ctx: Mut<AnalysisCtx>,
  state: Ref<FlowState>,
  bindingId: usize,
  isMutation: boolean,
  start: usize,
  end: usize,
): void {
  const b: Ref<Binding> = ctx.bindings[bindingId]!;
  if (b.isPrimitive) return;
  const info = state.handoffs.get(b.groupId);
  if (info === undefined) return;
  const h: Ref<HandoffInfo> = info!;
  if (h.onlyMutate && !isMutation) return;
  const verb = isMutation ? "mutated" : "used";
  const detail =
    h.kind === "stored"
      ? `'${b.name}' is ${verb} after being stored via ${h.action}`
      : h.kind === "transferred"
        ? `'${b.name}' is ${verb} after being transferred via ${h.action}`
        : h.kind === "sent"
          ? `'${b.name}' is ${verb} after being sent via ${h.action}`
          : `'${b.name}' is ${verb} after ${h.action}`;
  const noteMsg =
    h.kind === "stored"
      ? `stored here via ${h.action}`
      : h.kind === "transferred"
        ? `transferred here via ${h.action}`
        : h.kind === "sent"
          ? `sent here via ${h.action}`
          : `handed off here via ${h.action}`;
  ctx.hits.push({
    code: "W0030",
    kind: "use-after-handoff",
    message: detail,
    start,
    end,
    note: { message: noteMsg, start: h.start, end: h.end },
  });
}

function checkIteratingMutation(
  ctx: Mut<AnalysisCtx>,
  bindingId: usize,
  start: usize,
  end: usize,
): void {
  const b: Ref<Binding> = ctx.bindings[bindingId]!;
  for (let i = ctx.iterating.length; i > 0; i--) {
    const loop: Ref<IterLoop> = ctx.iterating[i - 1]!;
    if (loop.groupId === b.groupId) {
      const via =
        b.name === loop.name
          ? `'${loop.name}'`
          : `'${b.name}' (aliasing '${loop.name}')`;
      ctx.hits.push({
        code: "W0031",
        kind: "mutate-during-iteration",
        message: `mutating ${via} while iterating over '${loop.name}'`,
        start,
        end,
        note: {
          message: `iteration over '${loop.name}' starts here`,
          start: loop.start,
          end: loop.end,
        },
      });
      return;
    }
  }
}

function markMutated(
  ctx: Mut<AnalysisCtx>,
  state: Ref<FlowState>,
  name: string,
  start: usize,
  end: usize,
): void {
  const bid = state.env.get(name);
  if (bid === undefined) return;
  const b: Ref<Binding> = ctx.bindings[bid!]!;
  if (b.isPrimitive) return;
  checkHandoffUse(ctx, state, bid!, true, start, end);
  checkIteratingMutation(ctx, bid!, start, end);
  recordGroupEvent(ctx, bid!, "mutate", start, end);
}

function markRead(
  ctx: Mut<AnalysisCtx>,
  state: Ref<FlowState>,
  name: string,
  start: usize,
  end: usize,
): void {
  const bid = state.env.get(name);
  if (bid === undefined) return;
  const b: Ref<Binding> = ctx.bindings[bid!]!;
  if (b.isPrimitive) return;
  checkHandoffUse(ctx, state, bid!, false, start, end);
  recordGroupEvent(ctx, bid!, "read", start, end);
}

function markHandoff(
  ctx: Ref<AnalysisCtx>,
  state: Mut<FlowState>,
  name: string,
  kind: "closed" | "transferred" | "sent" | "stored",
  action: string,
  start: usize,
  end: usize,
  onlyMutate: boolean,
): void {
  const bid = state.env.get(name);
  if (bid === undefined) return;
  const b: Ref<Binding> = ctx.bindings[bid!]!;
  if (b.isPrimitive) return;
  state.handoffs.set(b.groupId, {
    kind,
    action,
    start,
    end,
    onlyMutate,
  });
}

function bindPattern(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  pat: Ref<Pattern>,
  typeNode: Ref<TypeNode | undefined>,
  isPrimFallback: boolean,
): void {
  if (pat.kind === "ident") {
    const isPrim =
      typeNode !== undefined
        ? isPrimitiveTypeNode(typeNode!, ctx.primitiveTypes)
        : isPrimFallback;
    newBinding(ctx, state, pat.name, isPrim);
  } else if (pat.kind === "default") {
    analyzeExpr(ctx, state, pat.value);
    bindPattern(ctx, state, pat.target, typeNode, isPrimFallback);
  } else if (pat.kind === "typed") {
    bindPattern(ctx, state, pat.target, pat.type, isPrimFallback);
  } else if (pat.kind === "object") {
    for (const p of pat.props) {
      bindPattern(ctx, state, p.value, undefined, false);
    }
    if (pat.rest !== undefined) {
      bindPattern(ctx, state, pat.rest!, undefined, false);
    }
  } else if (pat.kind === "array") {
    for (const el of pat.elements) {
      if (el !== undefined) bindPattern(ctx, state, el!, undefined, false);
    }
    if (pat.rest !== undefined) {
      bindPattern(ctx, state, pat.rest!, undefined, false);
    }
  }
}

// Collects outer groupIds mutated inside a closure expression.
function scanClosureMutatedGroups(
  node: AnyNode,
  ctx: Ref<AnalysisCtx>,
  state: Ref<FlowState>,
  shadowed: Ref<Set<string>>,
  out: Mut<usize[]>,
): void {
  if (node.of === "expr") {
    const e: Ref<Expr> = node.node;
    let targetName: string | undefined = undefined;
    if (e.kind === "assign" && e.target.kind !== "ident") {
      targetName = rootIdentName(e.target);
    } else if (e.kind === "update" && e.operand.kind !== "ident") {
      targetName = rootIdentName(e.operand);
    } else if (e.kind === "unary" && e.op === "delete") {
      targetName = rootIdentName(e.operand);
    } else if (e.kind === "call") {
      const callee = unwrapExpr(e.callee);
      if (callee.kind === "member" && MUTATING_METHODS.has(callee.name)) {
        targetName = rootIdentName(callee.object);
      }
    }
    if (targetName !== undefined && !shadowed.has(targetName!)) {
      const bid = state.env.get(targetName!);
      if (bid !== undefined && !ctx.bindings[bid!]!.isPrimitive) {
        const gid = ctx.bindings[bid!]!.groupId;
        if (!out.includes(gid)) out.push(gid);
      }
    }
  }
  forEachChild(node, (c) =>
    scanClosureMutatedGroups(c, ctx, state, shadowed, out),
  );
}

function handleTransferList(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  arg: Ref<Expr>,
  callStart: usize,
  callEnd: usize,
): void {
  const u = unwrapExpr(arg);
  if (u.kind === "array") {
    for (const el of u.elements) {
      if (el === undefined) continue;
      const item = unwrapExpr(el!);
      if (item.kind === "ident") {
        markHandoff(
          ctx,
          state,
          item.name,
          "transferred",
          "postMessage()",
          callStart,
          callEnd,
          false,
        );
      }
    }
  } else if (u.kind === "object") {
    for (const prop of u.props) {
      if (
        prop.kind === "property" &&
        typeof prop.key === "string" &&
        prop.key === "transfer"
      ) {
        handleTransferList(ctx, state, prop.value, callStart, callEnd);
      }
    }
  }
}

function analyzeCall(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  e: Ref<Expr>,
): void {
  if (e.kind !== "call") return;
  const callee = unwrapExpr(e.callee);

  // Check for iterating array/collection methods like arr.forEach(cb), arr.map(cb), etc.
  if (callee.kind === "member" && ITERATING_METHODS.has(callee.name)) {
    const objU = unwrapExpr(callee.object);
    let pushedIter = false;
    if (objU.kind === "ident") {
      markRead(ctx, state, objU.name, objU.start, objU.end);
      const bid = state.env.get(objU.name);
      if (bid !== undefined && !ctx.bindings[bid!]!.isPrimitive) {
        ctx.iterating.push({
          groupId: ctx.bindings[bid!]!.groupId,
          name: objU.name,
          start: e.start,
          end: e.end,
        });
        pushedIter = true;
      }
    } else {
      analyzeExpr(ctx, state, callee.object);
    }
    for (const arg of e.args) analyzeExpr(ctx, state, arg);
    if (pushedIter) ctx.iterating.pop();
    return;
  }

  // Check for Object.assign(target, ...sources)
  if (
    callee.kind === "member" &&
    callee.name === "assign" &&
    callee.object.kind === "ident" &&
    callee.object.name === "Object" &&
    e.args.length > 0
  ) {
    const first = unwrapExpr(e.args[0]!);
    if (first.kind === "ident") {
      markMutated(ctx, state, first.name, e.start, e.end);
    } else {
      analyzeExpr(ctx, state, e.args[0]!);
    }
    for (let i: usize = 1; i < e.args.length; i++) {
      analyzeExpr(ctx, state, e.args[i]!);
    }
    return;
  }

  // Check for postMessage(msg, [buf]) or worker.postMessage(msg, [buf])
  const isPostMessage =
    (callee.kind === "ident" && callee.name === "postMessage") ||
    (callee.kind === "member" && callee.name === "postMessage");
  if (isPostMessage) {
    if (callee.kind === "member") analyzeExpr(ctx, state, callee.object);
    for (const arg of e.args) analyzeExpr(ctx, state, arg);
    if (e.args.length >= 2) {
      handleTransferList(ctx, state, e.args[1]!, e.start, e.end);
    }
    return;
  }

  // Check for receiver-consuming handoff methods: x.close(), x.dispose(), x.transfer(), etc.
  if (callee.kind === "member" && RECEIVER_HANDOFF_METHODS.has(callee.name)) {
    const recv = unwrapExpr(callee.object);
    if (recv.kind === "ident") {
      // If already closed/transferred, flag double-close / use-after-handoff before updating.
      markRead(ctx, state, recv.name, recv.start, recv.end);
      for (const arg of e.args) analyzeExpr(ctx, state, arg);
      const kind: "closed" | "transferred" =
        callee.name === "transfer" || callee.name === "transferToFixedLength"
          ? "transferred"
          : "closed";
      markHandoff(
        ctx,
        state,
        recv.name,
        kind,
        `${callee.name}()`,
        e.start,
        e.end,
        false,
      );
      return;
    }
  }

  // Check for mutating method calls on a receiver: arr.push(x), map.set(k, v), etc.
  if (callee.kind === "member" && MUTATING_METHODS.has(callee.name)) {
    const root = rootIdentName(callee.object);
    for (const arg of e.args) analyzeExpr(ctx, state, arg);
    if (root !== undefined) {
      markMutated(ctx, state, root!, e.start, e.end);
    } else {
      analyzeExpr(ctx, state, callee.object);
    }
    // Check if an argument is stored into a container: list.push(x), map.set(k, x), set.add(x)
    if (CONTAINER_STORE_METHODS.has(callee.name)) {
      const valIdx: usize = callee.name === "set" ? 1 : 0;
      for (let i = valIdx; i < e.args.length; i++) {
        const argU = unwrapExpr(e.args[i]!);
        if (argU.kind === "ident" && argU.name !== root) {
          markHandoff(
            ctx,
            state,
            argU.name,
            "stored",
            `${callee.name}()`,
            e.start,
            e.end,
            true,
          );
        }
      }
    }
    return;
  }

  // Check for obj.send(x) where x is a non-primitive variable.
  if (callee.kind === "member" && callee.name === "send") {
    analyzeExpr(ctx, state, callee.object);
    for (const arg of e.args) analyzeExpr(ctx, state, arg);
    if (e.args.length > 0) {
      const argU = unwrapExpr(e.args[0]!);
      if (argU.kind === "ident") {
        markHandoff(
          ctx,
          state,
          argU.name,
          "sent",
          "send()",
          e.start,
          e.end,
          false,
        );
      }
    }
    return;
  }

  // General call: analyze callee and arguments.
  analyzeExpr(ctx, state, e.callee);
  for (const arg of e.args) analyzeExpr(ctx, state, arg);

  if (callee.kind === "ident") {
    // Check if calling a stored closure that mutates an outer group.
    const closureInfo = ctx.closureMutates.get(callee.name);
    if (closureInfo !== undefined) {
      const ci = closureInfo!;
      for (const gid of ci.groups) {
        // Record a mutation on a synthetic event for this closure handle.
        const ev: GroupEvent = {
          kind: "mutate",
          bindingId: ctx.bindings.length + 1000000,
          name: `${callee.name}()`,
          start: e.start,
          end: e.end,
          aliasStart: ci.defStart,
          aliasEnd: ci.defEnd,
          aliasSource: callee.name,
          hasAlias: true,
          inLoop: ctx.loopDepth > 0,
          isClosureCall: true,
          closureDefStart: ci.defStart,
          closureDefEnd: ci.defEnd,
        };
        const existing = ctx.groupEvents.get(gid);
        if (existing === undefined) {
          ctx.groupEvents.set(gid, [ev]);
        } else {
          let list = existing!.clone();
          list.push(ev);
          ctx.groupEvents.set(gid, list);
        }
      }
    }

    // Check standalone transfer/sink calls: close(x), dispose(x), transfer(x), send(x), etc.
    if (ARG_HANDOFF_FUNCTIONS.has(callee.name) && e.args.length > 0) {
      const argU = unwrapExpr(e.args[0]!);
      if (argU.kind === "ident") {
        const kind: "closed" | "transferred" | "sent" =
          callee.name === "send"
            ? "sent"
            : callee.name === "transfer"
              ? "transferred"
              : "closed";
        markHandoff(
          ctx,
          state,
          argU.name,
          kind,
          `${callee.name}()`,
          e.start,
          e.end,
          false,
        );
      }
    }

    // Check local function known to mutate specific parameters.
    const mutSet = ctx.mutatingParams.get(callee.name);
    if (mutSet !== undefined) {
      // Check for passing the same alias group to two arguments where at least one mutates.
      let argGroups: [usize, string, usize][] = [];
      for (let i: usize = 0; i < e.args.length; i++) {
        const argU = unwrapExpr(e.args[i]!);
        if (argU.kind === "ident") {
          const bid = state.env.get(argU.name);
          if (bid !== undefined && !ctx.bindings[bid!]!.isPrimitive) {
            const gid = ctx.bindings[bid!]!.groupId;
            if (mutSet!.has(i)) {
              markMutated(ctx, state, argU.name, e.start, e.end);
            }
            for (const [prevGid, prevName, prevIdx] of argGroups) {
              if (
                prevGid === gid &&
                (mutSet!.has(i) || mutSet!.has(prevIdx))
              ) {
                const desc =
                  prevName === argU.name
                    ? `'${argU.name}' is passed twice to '${callee.name}()', which mutates it through an alias`
                    : `'${prevName}' and '${argU.name}' alias the same value and are both passed to mutating call '${callee.name}()'`;
                ctx.hits.push({
                  code: "W0029",
                  kind: "aliased-mutation",
                  message: desc,
                  start: e.start,
                  end: e.end,
                });
              }
            }
            argGroups.push([gid, argU.name, i]);
          }
        }
      }
    }
  }
}

function analyzeExpr(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  e: Ref<Expr>,
): void {
  if (e.kind === "ident") {
    markRead(ctx, state, e.name, e.start, e.end);
    return;
  }
  if (e.kind === "call") {
    analyzeCall(ctx, state, e);
    return;
  }
  if (e.kind === "assign") {
    // Evaluate RHS first.
    analyzeExpr(ctx, state, e.value);
    const target = unwrapExpr(e.target);
    if (target.kind === "ident") {
      // Plain variable reassignment: breaks previous alias / handoff!
      if (e.op === "=") {
        const rhs = unwrapExpr(e.value);
        const isPrim = isPrimitiveExpr(e.value, ctx, state);
        if (!isPrim && !isFreshCopyExpr(e.value) && rhs.kind === "ident") {
          const srcId = state.env.get(rhs.name);
          if (srcId !== undefined && !ctx.bindings[srcId!]!.isPrimitive) {
            aliasBinding(ctx, state, target.name, srcId!, e.start, e.end);
            return;
          }
        }
        newBinding(ctx, state, target.name, isPrim);
      } else {
        // Compound assignment like x += 1 on a variable: read it.
        markRead(ctx, state, target.name, target.start, target.end);
      }
      return;
    }
    // Property or index assignment: obj.prop = val or arr[i] = val.
    if (target.kind === "index") analyzeExpr(ctx, state, target.index);
    const root = rootIdentName(target);
    if (root !== undefined) {
      markMutated(ctx, state, root!, e.start, e.end);
    } else {
      analyzeExpr(ctx, state, e.target);
    }
    // Storing a non-primitive variable into a container property/index: obj.prop = x.
    if (e.op === "=") {
      const rhs = unwrapExpr(e.value);
      if (rhs.kind === "ident" && rhs.name !== root) {
        const action =
          target.kind === "member" ? `.${target.name} = ...` : "[...] = ...";
        markHandoff(
          ctx,
          state,
          rhs.name,
          "stored",
          action,
          e.start,
          e.end,
          true,
        );
      }
    }
    return;
  }
  if (e.kind === "update") {
    const operand = unwrapExpr(e.operand);
    if (operand.kind === "ident") {
      markRead(ctx, state, operand.name, operand.start, operand.end);
      return;
    }
    const root = rootIdentName(operand);
    if (root !== undefined) {
      markMutated(ctx, state, root!, e.start, e.end);
    } else {
      analyzeExpr(ctx, state, e.operand);
    }
    return;
  }
  if (e.kind === "unary") {
    if (e.op === "delete") {
      const root = rootIdentName(e.operand);
      if (root !== undefined) {
        markMutated(ctx, state, root!, e.start, e.end);
        return;
      }
    }
    analyzeExpr(ctx, state, e.operand);
    return;
  }
  if (e.kind === "member") {
    analyzeExpr(ctx, state, e.object);
    return;
  }
  if (e.kind === "index") {
    analyzeExpr(ctx, state, e.object);
    analyzeExpr(ctx, state, e.index);
    return;
  }
  if (e.kind === "binary") {
    analyzeExpr(ctx, state, e.left);
    analyzeExpr(ctx, state, e.right);
    return;
  }
  if (e.kind === "conditional") {
    analyzeExpr(ctx, state, e.cond);
    let thenState = cloneState(state);
    let elseState = cloneState(state);
    analyzeExpr(ctx, thenState, e.then);
    analyzeExpr(ctx, elseState, e.else);
    const merged = mergeStates(thenState, elseState);
    state.handoffs = merged.handoffs;
    return;
  }
  if (e.kind === "array") {
    for (const el of e.elements) {
      if (el !== undefined) analyzeExpr(ctx, state, el!);
    }
    return;
  }
  if (e.kind === "object") {
    for (const prop of e.props) {
      analyzeObjectProp(ctx, state, prop);
    }
    return;
  }
  if (e.kind === "spread" || e.kind === "throw") {
    analyzeExpr(ctx, state, e.value);
    return;
  }
  if (e.kind === "template") {
    for (const ex of e.exprs) analyzeExpr(ctx, state, ex);
    return;
  }
  if (e.kind === "tagged") {
    analyzeExpr(ctx, state, e.tag);
    analyzeExpr(ctx, state, e.template);
    return;
  }
  if (e.kind === "new") {
    analyzeExpr(ctx, state, e.callee);
    if (e.args !== undefined) {
      for (const arg of e.args!) analyzeExpr(ctx, state, arg);
    }
    return;
  }
  if (e.kind === "as" || e.kind === "satisfies" || e.kind === "assertion") {
    analyzeExpr(ctx, state, e.expr);
    return;
  }
  if (e.kind === "nonNull" || e.kind === "comptime" || e.kind === "unsafe") {
    analyzeExpr(ctx, state, e.expr);
    return;
  }
  if (e.kind === "sequence") {
    for (const ex of e.exprs) analyzeExpr(ctx, state, ex);
    return;
  }
  if (e.kind === "yield") {
    if (e.value !== undefined) analyzeExpr(ctx, state, e.value!);
    return;
  }
  if (e.kind === "destructure") {
    analyzeExpr(ctx, state, e.value);
    return;
  }
  if (e.kind === "arrow") {
    let inner = cloneState(state);
    for (const p of e.params) {
      bindPattern(ctx, inner, p.pattern, p.type, false);
    }
    if (Array.isArray(e.body)) {
      analyzeBlock(ctx, inner, e.body);
    } else {
      analyzeExpr(ctx, inner, e.body);
    }
    return;
  }
  if (e.kind === "function") {
    let inner = cloneState(state);
    for (const p of e.params) {
      bindPattern(ctx, inner, p.pattern, p.type, false);
    }
    analyzeBlock(ctx, inner, e.body);
    return;
  }
  if (e.kind === "class") {
    analyzeClassMembers(ctx, e.members);
    return;
  }
  if (e.kind === "pipe") {
    analyzeExpr(ctx, state, e.value);
    analyzeExpr(ctx, state, e.body);
    return;
  }
  if (e.kind === "match") {
    analyzeExpr(ctx, state, e.subject);
    for (const arm of e.arms) {
      let armState = cloneState(state);
      bindPattern(ctx, armState, arm.pattern, undefined, false);
      if (arm.guard !== undefined) analyzeExpr(ctx, armState, arm.guard!);
      if (arm.body.kind === "block") {
        analyzeBlock(ctx, armState, arm.body.body);
      } else {
        analyzeExpr(ctx, armState, arm.body);
      }
    }
    return;
  }
}

function analyzeObjectProp(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  prop: Ref<ObjectProp>,
): void {
  if (prop.kind === "property") {
    analyzeExpr(ctx, state, prop.value);
  } else if (prop.kind === "shorthand") {
    markRead(ctx, state, prop.name, prop.start, prop.end);
    if (prop.default !== undefined) analyzeExpr(ctx, state, prop.default!);
  } else if (prop.kind === "spread") {
    analyzeExpr(ctx, state, prop.value);
  } else if (
    prop.kind === "method" ||
    prop.kind === "get" ||
    prop.kind === "set"
  ) {
    let inner = cloneState(state);
    for (const p of prop.params) {
      bindPattern(ctx, inner, p.pattern, p.type, false);
    }
    analyzeBlock(ctx, inner, prop.body);
  }
}

function analyzeBlock(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  stmts: Ref<Stmt[]>,
): void {
  // Save outer env so block-scoped declarations do not leak out.
  let savedEnv = new Map<string, usize>();
  for (const [k, v] of state.env) savedEnv.set(k, v);
  for (const st of stmts) {
    if (state.terminated) break;
    analyzeStmt(ctx, state, st);
  }
  state.env = savedEnv;
}

function analyzeStmt(
  ctx: Mut<AnalysisCtx>,
  state: Mut<FlowState>,
  st: Ref<Stmt>,
): void {
  if (st.kind === "expr") {
    analyzeExpr(ctx, state, st.expr);
    return;
  }
  if (st.kind === "let") {
    for (const d of st.declarations) {
      if (d.init !== undefined) {
        const init: Ref<Expr> = d.init!;
        const rhs = unwrapExpr(init);
        // Check if this declaration creates an alias: const b = a
        if (d.target.kind === "ident") {
          const isPrimType =
            d.type !== undefined &&
            isPrimitiveTypeNode(d.type!, ctx.primitiveTypes);
          const isPrimVal = isPrimType || isPrimitiveExpr(init, ctx, state);
          // Check if RHS is a stored closure that mutates an outer variable.
          if (rhs.kind === "arrow" || rhs.kind === "function") {
            let shadowed = new Set<string>();
            for (const p of rhs.params) {
              if (p.pattern.kind === "ident") shadowed.add(p.pattern.name);
            }
            let mutatedGroups: usize[] = [];
            if (rhs.kind === "function") {
              scanClosureMutatedGroups(
                { of: "stmts", node: rhs.body },
                ctx,
                state,
                shadowed,
                mutatedGroups,
              );
            } else if (Array.isArray(rhs.body)) {
              scanClosureMutatedGroups(
                { of: "stmts", node: rhs.body },
                ctx,
                state,
                shadowed,
                mutatedGroups,
              );
            } else {
              scanClosureMutatedGroups(
                { of: "expr", node: rhs.body },
                ctx,
                state,
                shadowed,
                mutatedGroups,
              );
            }
            if (mutatedGroups.length > 0) {
              ctx.closureMutates.set(d.target.name, {
                groups: mutatedGroups,
                defStart: d.start,
                defEnd: d.end,
              });
            }
          }
          // Evaluate RHS (note: for direct alias `const b = a`, check handoff on `a`
          // without counting the alias creation itself as an independent read of `a`).
          if (!isPrimVal && !isFreshCopyExpr(init) && rhs.kind === "ident") {
            const srcId = state.env.get(rhs.name);
            if (srcId !== undefined && !ctx.bindings[srcId!]!.isPrimitive) {
              checkHandoffUse(ctx, state, srcId!, false, rhs.start, rhs.end);
              aliasBinding(ctx, state, d.target.name, srcId!, d.start, d.end);
              continue;
            }
          }
          analyzeExpr(ctx, state, init);
          newBinding(ctx, state, d.target.name, isPrimVal);
          continue;
        }
        analyzeExpr(ctx, state, init);
      }
      bindPattern(ctx, state, d.target, d.type, false);
    }
    return;
  }
  if (st.kind === "return") {
    if (st.value !== undefined) {
      analyzeExpr(ctx, state, st.value!);
      const u = unwrapExpr(st.value!);
      if (u.kind === "ident") {
        const bid = state.env.get(u.name);
        if (bid !== undefined && !ctx.bindings[bid!]!.isPrimitive) {
          state.returnedGroup = ctx.bindings[bid!]!.groupId;
          state.returnedStart = st.start;
          state.returnedEnd = st.end;
        }
      }
    }
    state.terminated = true;
    return;
  }
  if (st.kind === "throw") {
    analyzeExpr(ctx, state, st.value);
    state.terminated = true;
    return;
  }
  if (st.kind === "break" || st.kind === "continue") {
    state.terminated = true;
    return;
  }
  if (st.kind === "block") {
    analyzeBlock(ctx, state, st.body);
    return;
  }
  if (st.kind === "if") {
    analyzeExpr(ctx, state, st.cond);
    let thenState = cloneState(state);
    analyzeBlock(ctx, thenState, st.then);
    let elseState = cloneState(state);
    if (st.else !== undefined) {
      analyzeBlock(ctx, elseState, st.else!);
    }
    const merged = mergeStates(thenState, elseState);
    state.handoffs = merged.handoffs;
    state.terminated = merged.terminated;
    if (merged.returnedGroup !== undefined) {
      state.returnedGroup = merged.returnedGroup!;
      state.returnedStart = merged.returnedStart;
      state.returnedEnd = merged.returnedEnd;
    }
    return;
  }
  if (st.kind === "while") {
    analyzeExpr(ctx, state, st.cond);
    ctx.loopDepth++;
    let bodyState = cloneState(state);
    analyzeBlock(ctx, bodyState, st.body);
    ctx.loopDepth--;
    // Loop may execute 0 times, so do not mark outer state terminated.
    for (const [k, v] of bodyState.handoffs) {
      if (!state.handoffs.has(k)) state.handoffs.set(k, { ...v });
    }
    return;
  }
  if (st.kind === "doWhile") {
    ctx.loopDepth++;
    let bodyState = cloneState(state);
    analyzeBlock(ctx, bodyState, st.body);
    analyzeExpr(ctx, bodyState, st.cond);
    ctx.loopDepth--;
    for (const [k, v] of bodyState.handoffs) {
      if (!state.handoffs.has(k)) state.handoffs.set(k, { ...v });
    }
    return;
  }
  if (st.kind === "for") {
    let loopState = cloneState(state);
    if (st.init !== undefined) analyzeStmt(ctx, loopState, st.init!);
    if (st.test !== undefined) analyzeExpr(ctx, loopState, st.test!);
    ctx.loopDepth++;
    analyzeBlock(ctx, loopState, st.body);
    if (st.update !== undefined) analyzeExpr(ctx, loopState, st.update!);
    ctx.loopDepth--;
    for (const [k, v] of loopState.handoffs) {
      if (!state.handoffs.has(k)) state.handoffs.set(k, { ...v });
    }
    return;
  }
  if (st.kind === "forOf" || st.kind === "forIn") {
    analyzeExpr(ctx, state, st.right);
    let pushedIter = false;
    const rightU = unwrapExpr(st.right);
    // Track iterating over `arr` or `map.keys()` / `map.values()` / `map.entries()`.
    // Copies like `arr.slice()` or `[...arr]` do NOT push onto `iterating`.
    let iterName: string | undefined = undefined;
    if (rightU.kind === "ident") {
      iterName = rightU.name;
    } else if (rightU.kind === "call") {
      const callee = unwrapExpr(rightU.callee);
      if (
        callee.kind === "member" &&
        (callee.name === "keys" ||
          callee.name === "values" ||
          callee.name === "entries")
      ) {
        const objU = unwrapExpr(callee.object);
        if (objU.kind === "ident") iterName = objU.name;
      }
    }
    if (iterName !== undefined) {
      const bid = state.env.get(iterName!);
      if (bid !== undefined && !ctx.bindings[bid!]!.isPrimitive) {
        ctx.iterating.push({
          groupId: ctx.bindings[bid!]!.groupId,
          name: iterName!,
          start: st.start,
          end: st.right.end,
        });
        pushedIter = true;
      }
    }
    let loopState = cloneState(state);
    if (st.left.kind === "let") {
      analyzeStmt(ctx, loopState, st.left);
    } else if (
      st.left.kind === "ident" ||
      st.left.kind === "object" ||
      st.left.kind === "array"
    ) {
      bindPattern(ctx, loopState, st.left, undefined, false);
    }
    ctx.loopDepth++;
    analyzeBlock(ctx, loopState, st.body);
    ctx.loopDepth--;
    if (pushedIter) ctx.iterating.pop();
    for (const [k, v] of loopState.handoffs) {
      if (!state.handoffs.has(k)) state.handoffs.set(k, { ...v });
    }
    return;
  }
  if (st.kind === "switch") {
    analyzeExpr(ctx, state, st.discriminant);
    for (const c of st.cases) {
      if (c.test !== undefined) analyzeExpr(ctx, state, c.test!);
      let caseState = cloneState(state);
      analyzeBlock(ctx, caseState, c.body);
    }
    return;
  }
  if (st.kind === "try") {
    let tryState = cloneState(state);
    analyzeBlock(ctx, tryState, st.block);
    if (st.handler !== undefined) {
      let catchState = cloneState(state);
      if (st.param !== undefined) {
        bindPattern(ctx, catchState, st.param!, st.paramType, false);
      }
      analyzeBlock(ctx, catchState, st.handler!);
    }
    if (st.finalizer !== undefined) {
      let finState = cloneState(state);
      if (tryState.returnedGroup !== undefined) {
        finState.handoffs.set(tryState.returnedGroup!, {
          kind: "stored",
          action: "return",
          start: tryState.returnedStart,
          end: tryState.returnedEnd,
          onlyMutate: true,
        });
      }
      analyzeBlock(ctx, finState, st.finalizer!);
    }
    return;
  }
  if (st.kind === "labeled") {
    analyzeStmt(ctx, state, st.body);
    return;
  }
  if (st.kind === "function" && st.body !== undefined) {
    analyzeFunction(ctx, st.params, st.body!);
    return;
  }
  if (st.kind === "class") {
    analyzeClassMembers(ctx, st.members);
    return;
  }
  if (st.kind === "export") {
    analyzeStmt(ctx, state, st.body);
    return;
  }
  if (st.kind === "exportDefault") {
    if (st.declaration !== undefined) analyzeStmt(ctx, state, st.declaration!);
    if (st.value !== undefined) analyzeExpr(ctx, state, st.value!);
    return;
  }
  if (st.kind === "namespace" && st.body !== undefined) {
    analyzeBlock(ctx, state, st.body!);
    return;
  }
  if (st.kind === "unsafe" || st.kind === "comptime") {
    analyzeBlock(ctx, state, st.body);
    return;
  }
}

function analyzeClassMembers(
  ctx: Mut<AnalysisCtx>,
  members: Ref<ClassMember[]>,
): void {
  for (const m of members) {
    if (
      (m.kind === "method" ||
        m.kind === "constructor" ||
        m.kind === "get" ||
        m.kind === "set") &&
      m.body !== undefined
    ) {
      analyzeFunction(ctx, m.params, m.body!);
    } else if (m.kind === "staticBlock") {
      analyzeFunction(ctx, [], m.body);
    }
  }
}

function analyzeFunction(
  ctx: Mut<AnalysisCtx>,
  params: Ref<Param[]>,
  body: Ref<Stmt[]>,
): void {
  // Each function body gets its own fresh FlowState and group-event table so
  // alias analysis is scoped accurately to the function.
  let savedEvents = ctx.groupEvents.clone();
  let savedClosures = ctx.closureMutates.clone();
  ctx.groupEvents = new Map<usize, GroupEvent[]>();
  ctx.closureMutates = new Map<
    string,
    { groups: usize[]; defStart: usize; defEnd: usize }
  >();

  let state: FlowState = {
    env: new Map<string, usize>(),
    handoffs: new Map<usize, HandoffInfo>(),
    terminated: false,
    returnedStart: 0,
    returnedEnd: 0,
  };
  for (const p of params) {
    bindPattern(ctx, state, p.pattern, p.type, false);
  }
  for (const st of body) {
    if (state.terminated) break;
    analyzeStmt(ctx, state, st);
  }

  finalizeAliasEvents(ctx);
  ctx.groupEvents = savedEvents;
  ctx.closureMutates = savedClosures;
}

// Emits W0029 for any alias group where a value is mutated through one name while
// another name for the same value is still read or mutated afterwards.
function finalizeAliasEvents(ctx: Mut<AnalysisCtx>): void {
  for (const [_gid, events] of ctx.groupEvents) {
    if (events.length < 2) continue;
    for (let i: usize = 0; i < events.length; i++) {
      const ev: Ref<GroupEvent> = events[i]!;
      if (ev.kind !== "mutate") continue;
      // Look for another binding in the same alias group used after this mutation
      // (or in the same loop body, where the next iteration runs after this mutation).
      let other: GroupEvent | undefined = undefined;
      for (let j: usize = i + 1; j < events.length; j++) {
        const cand: Ref<GroupEvent> = events[j]!;
        if (cand.bindingId === ev.bindingId) continue;
        // Skip pairing a closure's own body event with its own call site.
        if (
          cand.isClosureCall &&
          ev.start >= cand.closureDefStart &&
          ev.end <= cand.closureDefEnd
        ) {
          continue;
        }
        if (
          ev.isClosureCall &&
          ((cand.start >= ev.closureDefStart && cand.end <= ev.closureDefEnd) ||
            cand.kind !== "mutate")
        ) {
          continue;
        }
        other = { ...cand };
        break;
      }
      if (other === undefined && ev.inLoop) {
        for (let j: usize = 0; j < i; j++) {
          const cand: Ref<GroupEvent> = events[j]!;
          if (!cand.inLoop || cand.bindingId === ev.bindingId) continue;
          if (
            cand.isClosureCall &&
            ev.start >= cand.closureDefStart &&
            ev.end <= cand.closureDefEnd
          ) {
            continue;
          }
          if (
            ev.isClosureCall &&
            ((cand.start >= ev.closureDefStart &&
              cand.end <= ev.closureDefEnd) ||
              cand.kind !== "mutate")
          ) {
            continue;
          }
          other = { ...cand };
          break;
        }
      }
      if (other === undefined) continue;
      const otherEv: Ref<GroupEvent> = other!;
      const noteInfo: OwnershipNote | undefined = ev.hasAlias
        ? {
            message: `'${ev.name}' aliases '${ev.aliasSource}' here`,
            start: ev.aliasStart,
            end: ev.aliasEnd,
          }
        : otherEv.hasAlias
          ? {
              message: `'${otherEv.name}' aliases '${otherEv.aliasSource}' here`,
              start: otherEv.aliasStart,
              end: otherEv.aliasEnd,
            }
          : {
              message: `also used through '${otherEv.name}' here`,
              start: otherEv.start,
              end: otherEv.end,
            };
      const otherAct = otherEv.kind === "mutate" ? "mutated" : "read";
      ctx.hits.push({
        code: "W0029",
        kind: "aliased-mutation",
        message: `'${ev.name}' mutates a value that is also ${otherAct} through '${otherEv.name}'`,
        start: ev.start,
        end: ev.end,
        note: noteInfo,
      });
    }
  }
}

function dedupeAndSort(hits: Mut<OwnershipHit[]>): OwnershipHit[] {
  hits.sort((a, b) => {
    if (a.start !== b.start) return (a.start as i64) - (b.start as i64);
    if (a.end !== b.end) return (a.end as i64) - (b.end as i64);
    return a.code < b.code ? -1 : a.code > b.code ? 1 : 0;
  });
  let out: OwnershipHit[] = [];
  for (const h of hits) {
    if (
      out.length > 0 &&
      out[out.length - 1]!.code === h.code &&
      out[out.length - 1]!.start === h.start &&
      out[out.length - 1]!.end === h.end
    ) {
      continue;
    }
    if (h.note !== undefined) {
      out.push({
        code: h.code,
        kind: h.kind,
        message: h.message,
        start: h.start,
        end: h.end,
        note: { ...h.note! },
      });
    } else {
      out.push({
        code: h.code,
        kind: h.kind,
        message: h.message,
        start: h.start,
        end: h.end,
      });
    }
  }
  return out;
}

// Parses `src` as TypeScript (falling back to statement-level recovery when TS-only
// constructs fail to parse) and returns ownership lint diagnostics.
export function analyzeTsOwnership(src: string): OwnershipHit[] {
  return analyzeTsOwnershipWithMeta(src).hits;
}

function analyzeTsOwnershipWithMeta(src: string): {
  hits: OwnershipHit[];
  parseErrors: usize;
} {
  const clean = src.replace(/^\uFEFF/, "");
  let ids: Ids = { last: 0 };
  let program: Stmt[];
  let parseErrors: usize = 0;
  try {
    program = parse(clean, ids, true);
  } catch (_e) {
    try {
      let recIds: Ids = { last: 0 };
      const rec = parseRecovering(clean, recIds);
      program = rec.program;
      parseErrors = rec.errors.length;
    } catch (_e2) {
      return { hits: [], parseErrors: 1 };
    }
  }

  let ctx: AnalysisCtx = {
    primitiveTypes: collectPrimitiveTypes(program),
    mutatingParams: collectMutatingFunctions(program),
    bindings: [],
    nextGroup: 1,
    groupEvents: new Map<usize, GroupEvent[]>(),
    iterating: [],
    loopDepth: 0,
    hits: [],
    closureMutates: new Map<
      string,
      { groups: usize[]; defStart: usize; defEnd: usize }
    >(),
  };

  let topState: FlowState = {
    env: new Map<string, usize>(),
    handoffs: new Map<usize, HandoffInfo>(),
    terminated: false,
    returnedStart: 0,
    returnedEnd: 0,
  };
  for (const st of program) {
    analyzeStmt(ctx, topState, st);
  }
  finalizeAliasEvents(ctx);
  return { hits: dedupeAndSort(ctx.hits), parseErrors };
}

/** @throws {IoError} */
export function analyzeTsOwnershipFile(path: string): OwnershipReport {
  const src = readFileSync(path, "utf8").replace(/^\uFEFF/, "");
  const res = analyzeTsOwnershipWithMeta(src);
  return {
    file: path,
    src,
    hits: res.hits,
    parseErrors: res.parseErrors,
  };
}

// Collects `.ts`, `.tsx`, and `.mts` files from the given paths (files or directories).
export function collectTsOwnershipFiles(paths: Ref<string[]>): {
  files: string[];
  problems: string[];
} {
  let files: string[] = [];
  let problems: string[] = [];
  for (const p of paths) {
    if (!existsSync(p)) {
      problems.push(`fishc lint --ownership: can't find '${p}'`);
      continue;
    }
    try {
      if (statSync(p).isDirectory()) {
        let found = sources(p);
        found.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
        for (const f of found) files.push(f);
      } else if (!/\.d\.(ts|mts)$/.test(p)) {
        files.push(p);
      }
    } catch (e) {
      problems.push(
        `fishc lint --ownership: can't read '${p}': ${(e as { message: string }).message}`,
      );
    }
  }
  return { files, problems };
}

// Renders ownership hits for one file in human-readable diagnostic format.
export function formatOwnershipHuman(
  shownPath: string,
  src: string,
  hits: Ref<OwnershipHit[]>,
): string {
  let blocks: string[] = [];
  for (const hit of hits) {
    const note: Note | undefined =
      hit.note !== undefined
        ? {
            message: hit.note!.message,
            start: hit.note!.start,
            end: hit.note!.end,
          }
        : undefined;
    const err = new CompileError(
      hit.code,
      hit.message,
      hit.start,
      hit.end,
      note,
    );
    blocks.push(formatError(err, shownPath, src, "warning"));
  }
  return blocks.join("\n");
}

// Renders ownership hits across all linted files as a JSON string.
export function formatOwnershipJson(
  entries: Ref<{ file: string; src: string; hits: OwnershipHit[] }[]>,
): string {
  let reported: {
    file: string;
    code: string;
    kind: string;
    level: string;
    message: string;
    start: usize;
    end: usize;
    line: usize;
    column: usize;
    endLine: usize;
    endColumn: usize;
    note?: {
      message: string;
      start: usize;
      end: usize;
      line: usize;
      column: usize;
    };
  }[] = [];
  let hitFiles: usize = 0;
  for (const entry of entries) {
    if (entry.hits.length > 0) hitFiles++;
    for (const hit of entry.hits) {
      const from = locate(entry.src, hit.start);
      const until = locate(entry.src, hit.end);
      if (hit.note !== undefined) {
        const noteLoc = locate(entry.src, hit.note!.start);
        reported.push({
          file: entry.file,
          code: hit.code,
          kind: hit.kind,
          level: "warning",
          message: hit.message,
          start: hit.start,
          end: hit.end,
          line: from.line,
          column: from.col,
          endLine: until.line,
          endColumn: until.col,
          note: {
            message: hit.note!.message,
            start: hit.note!.start,
            end: hit.note!.end,
            line: noteLoc.line,
            column: noteLoc.col,
          },
        });
      } else {
        reported.push({
          file: entry.file,
          code: hit.code,
          kind: hit.kind,
          level: "warning",
          message: hit.message,
          start: hit.start,
          end: hit.end,
          line: from.line,
          column: from.col,
          endLine: until.line,
          endColumn: until.col,
        });
      }
    }
  }
  return JSON.stringify({ hits: reported, files: hitFiles }, null, 2);
}
