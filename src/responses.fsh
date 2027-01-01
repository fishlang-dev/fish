// Static analysis of route handler responses: inspects return statements (and arrow expression
// bodies) of handlers returning `Response` / `Promise<Response>` for `Response.json(value, init?)`,
// `new Response(null, { status: 204 })`, and `Response.redirect(...)`, plus thrown `IntoResponse`
// error classes whose `intoResponse()` status is known while compiling.
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type BodyId,
  type ClassId,
  type ClassInfo,
  type Instance,
  type InstanceId,
} from "./arenas.fsh";
import type { Route, Tables } from "./compilation.fsh";
import { walkWhile } from "./nodes.fsh";
import type { Expr, Stmt } from "./parser.fsh";
import { cloneExpr } from "./rebuild.fsh";
import {
  type ClassType,
  type Type,
  type Typing,
  type UnionType,
} from "./typing.fsh";

export type ResponseBodyKind = "json" | "empty" | "text";

export type RouteResponse = {
  status: i64;
  kind: ResponseBodyKind;
  types: Type[];
};

export type AnalyzedResponses = {
  byStatus: RouteResponse[];
  hasUnknown: boolean;
};

// Standard HTTP reason phrase for OpenAPI response descriptions.
export function statusDescription(status: i64): string {
  switch (status) {
    case 200:
      return "OK";
    case 201:
      return "Created";
    case 202:
      return "Accepted";
    case 204:
      return "No Content";
    case 301:
      return "Moved Permanently";
    case 302:
      return "Found";
    case 303:
      return "See Other";
    case 304:
      return "Not Modified";
    case 307:
      return "Temporary Redirect";
    case 308:
      return "Permanent Redirect";
    case 400:
      return "Bad Request";
    case 401:
      return "Unauthorized";
    case 403:
      return "Forbidden";
    case 404:
      return "Not Found";
    case 405:
      return "Method Not Allowed";
    case 409:
      return "Conflict";
    case 410:
      return "Gone";
    case 415:
      return "Unsupported Media Type";
    case 422:
      return "Unprocessable Content";
    case 429:
      return "Too Many Requests";
    case 500:
      return "Internal Server Error";
    case 502:
      return "Bad Gateway";
    case 503:
      return "Service Unavailable";
    case 504:
      return "Gateway Timeout";
    default:
      return `HTTP ${status}`;
  }
}

// Finds the checked concrete Instance for a route's handler, if any.
function findHandlerInstance(
  tables: Ref<Tables>,
  route: Ref<Route>,
): InstanceId | undefined {
  const arenas: Ref<Arenas> = tables.arenas;
  const count = arenas.instanceCount();
  if (route.handlerBody !== undefined) {
    const target = route.handlerBody!;
    for (let i: usize = 1; i <= count; i++) {
      const inst = arenas.instanceOf(i as InstanceId);
      if (!inst.concrete || inst.retired === true) continue;
      if (inst.body === target) return i as InstanceId;
    }
    return undefined;
  }
  if (route.handlerLocal !== undefined) {
    const localType = arenas.localOf(route.handlerLocal!).type;
    if (
      typeof localType === "string" ||
      tables.typing.kindOf(localType) !== "closure"
    )
      return undefined;
    for (let i: usize = 1; i <= count; i++) {
      const inst = arenas.instanceOf(i as InstanceId);
      if (!inst.concrete || inst.retired === true) continue;
      if (inst.closure !== undefined && inst.closure! === localType)
        return i as InstanceId;
    }
    return undefined;
  }
  if (route.handlerId !== undefined) {
    const targetId = route.handlerId!;
    for (let i: usize = 1; i <= count; i++) {
      const inst = arenas.instanceOf(i as InstanceId);
      if (!inst.concrete || inst.retired === true) continue;
      const b = bodyOf(arenas, inst);
      if (b.closure?.made === true) continue;
      if (b.id === targetId) return i as InstanceId;
    }
    if (route.handlerStart !== undefined && route.handlerEnd !== undefined) {
      const start = route.handlerStart!;
      const end = route.handlerEnd!;
      for (let i: usize = 1; i <= count; i++) {
        const inst = arenas.instanceOf(i as InstanceId);
        if (!inst.concrete || inst.retired === true) continue;
        const b = bodyOf(arenas, inst);
        if (b.closure?.made === true) continue;
        if (b.start === start && b.end === end) return i as InstanceId;
      }
    }
  }
  return undefined;
}

// Finds a concrete checked Instance for a BodyId.
function findBodyInstance(
  arenas: Ref<Arenas>,
  target: BodyId,
): InstanceId | undefined {
  const count = arenas.instanceCount();
  for (let i: usize = 1; i <= count; i++) {
    const inst = arenas.instanceOf(i as InstanceId);
    if (!inst.concrete || inst.retired === true) continue;
    if (inst.body === target) return i as InstanceId;
  }
  return undefined;
}

// Finds the ClassInfo for a ClassType.
function findClassInfo(
  arenas: Ref<Arenas>,
  c: ClassType,
): Ref<ClassInfo> | undefined {
  const count = arenas.classCount();
  for (let i: usize = 1; i <= count; i++) {
    const info = arenas.classOf(i as ClassId);
    if (info.type === c) return info;
  }
  return undefined;
}

// Looks up `intoResponse` method BodyId on a class or its base chain.
function findIntoResponseBody(
  arenas: Ref<Arenas>,
  c: ClassType,
): { body: BodyId; info: Ref<ClassInfo> } | undefined {
  let info = findClassInfo(arenas, c);
  let depth: usize = 0;
  while (info !== undefined && depth < 16) {
    const found = info!.methods.get("intoResponse");
    if (found !== undefined) return { body: found!, info: info! };
    if (info!.base === undefined) break;
    info = arenas.classOf(info!.base!);
    depth++;
  }
  return undefined;
}

// Adds a discovered response outcome to `out`, merging entries that share a status code.
function addOutcome(
  out: Mut<RouteResponse[]>,
  status: i64,
  kind: ResponseBodyKind,
  bodyType: Type | undefined,
): void {
  for (let i: usize = 0; i < out.length; i++) {
    if (out[i]!.status !== status) continue;
    let existing: Mut<RouteResponse> = out[i]!;
    if (kind === "json" && bodyType !== undefined) {
      if (existing.kind !== "json") existing.kind = "json";
      if (!existing.types.includes(bodyType!)) existing.types.push(bodyType!);
    } else if (kind === "text" && existing.kind === "empty") {
      existing.kind = "text";
    }
    return;
  }
  let types: Type[] = [];
  if (kind === "json" && bodyType !== undefined) types.push(bodyType!);
  out.push({ status, kind, types });
}

// Looks up a `const` local initializer in `stmts` (ignoring nested functions/arrows/classes).
function findConstInit(stmts: Ref<Stmt[]>, name: string): Expr | undefined {
  let found: Expr | undefined = undefined;
  let count: usize = 0;
  walkWhile({ of: "stmts", node: stmts }, (n) => {
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      n.node.kind === "let" &&
      n.node.keyword === "const"
    ) {
      for (const d of n.node.declarations) {
        if (d.target.kind === "ident" && d.target.name === name) {
          count++;
          if (d.init !== undefined) found = cloneExpr(d.init!);
        }
      }
    }
    return true;
  });
  return count === 1 ? found : undefined;
}

// Evaluates a compile-time known integer literal from an expression, its type, or a local const.
function evalInt(
  e: Ref<Expr>,
  inst: Ref<Instance>,
  typing: Ref<Typing>,
  stmts: Ref<Stmt[]>,
  depth: usize = 0,
): i64 | undefined {
  if (depth > 8) return undefined;
  if (e.kind === "int") {
    const parsed = parseInt(`${e.value}`);
    return parsed === null ? undefined : parsed!;
  }
  if (e.kind === "unary" && e.op === "+")
    return evalInt(e.operand, inst, typing, stmts, depth + 1);
  if (e.kind === "as" || e.kind === "satisfies")
    return evalInt(e.expr, inst, typing, stmts, depth + 1);
  const t = inst.types.get(e);
  if (t !== undefined && typeof t !== "string") {
    const r = typing.rec(t!);
    if (r.kind === "literal" && typeof r.value === "bigint") {
      const parsed = parseInt(`${r.value}`);
      if (parsed !== null) return parsed!;
    }
  }
  if (e.kind === "ident") {
    const init = findConstInit(stmts, e.name);
    if (init !== undefined)
      return evalInt(init!, inst, typing, stmts, depth + 1);
  }
  return undefined;
}

// Result of inspecting `init` for a status code: a concrete status, a `this.<field>` reference
// (for `intoResponse()` methods like `ApiError`), or `unknown`.
type StatusResult =
  | { kind: "known"; status: i64 }
  | { kind: "thisField"; field: string }
  | { kind: "unknown" };

function isHttpStatus(n: i64): boolean {
  return n >= 100 && n <= 599;
}

function extractInitStatus(
  init: Ref<Expr>,
  inst: Ref<Instance>,
  typing: Ref<Typing>,
  stmts: Ref<Stmt[]>,
): StatusResult {
  if (
    init.kind === "null" ||
    (init.kind === "ident" && init.name === "undefined")
  )
    return { kind: "known", status: 200 };
  const direct = evalInt(init, inst, typing, stmts);
  if (direct !== undefined)
    return isHttpStatus(direct!)
      ? { kind: "known", status: direct! }
      : { kind: "unknown" };
  if (init.kind === "object") {
    let hasSpread = false;
    let statusExpr: Ref<Expr> | undefined = undefined;
    let shorthandStatus = false;
    for (const p of init.props) {
      if (p.kind === "spread") {
        hasSpread = true;
        statusExpr = undefined;
        shorthandStatus = false;
      } else if (
        p.kind === "property" &&
        typeof p.key === "string" &&
        p.key === "status"
      ) {
        statusExpr = p.value;
        shorthandStatus = false;
      } else if (p.kind === "shorthand" && p.name === "status") {
        statusExpr = undefined;
        shorthandStatus = true;
      }
    }
    if (statusExpr !== undefined) {
      const se: Ref<Expr> = statusExpr!;
      const s = evalInt(se, inst, typing, stmts);
      if (s !== undefined)
        return isHttpStatus(s!)
          ? { kind: "known", status: s! }
          : { kind: "unknown" };
      if (se.kind === "member" && se.object.kind === "this")
        return { kind: "thisField", field: se.name };
      return { kind: "unknown" };
    }
    if (shorthandStatus) {
      const localInit = findConstInit(stmts, "status");
      if (localInit !== undefined) {
        const s = evalInt(localInit!, inst, typing, stmts);
        if (s !== undefined)
          return isHttpStatus(s!)
            ? { kind: "known", status: s! }
            : { kind: "unknown" };
      }
      return { kind: "unknown" };
    }
    return hasSpread ? { kind: "unknown" } : { kind: "known", status: 200 };
  }
  return { kind: "unknown" };
}

// Extracts the JSON payload type of `Response.json(arg0, ...)`.
function jsonArgType(
  call: Ref<Extract<Expr, { kind: "call" }>>,
  inst: Ref<Instance>,
  arenas: Ref<Arenas>,
): Type | undefined {
  const arg0: Ref<Expr> = call.args[0]!;
  const direct = inst.types.get(arg0);
  if (direct !== undefined) return direct;
  const calleeInstId = inst.calls.get(call);
  if (calleeInstId !== undefined) {
    const bound = arenas.instanceOf(calleeInstId!).bindings.get("T");
    if (bound !== undefined) return bound;
  }
  return undefined;
}

// Collects all return expressions in `stmts` belonging directly to this body (not nested functions).
function collectReturnExprs(stmts: Ref<Stmt[]>): Expr[] {
  let out: Expr[] = [];
  walkWhile({ of: "stmts", node: stmts }, (n) => {
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      n.node.kind === "return" &&
      n.node.value !== undefined
    )
      out.push(cloneExpr(n.node.value!));
    return true;
  });
  return out;
}

type FieldOutcome = {
  field: string;
  kind: ResponseBodyKind;
  bodyType: Type | undefined;
};

type BodyAnalysis = {
  outcomes: RouteResponse[];
  fieldOutcomes: FieldOutcome[];
  hasUnknown: boolean;
  sawReturn: boolean;
};

// Classifies a single returned expression inside `inst`.
function classifyReturnExpr(
  e: Ref<Expr>,
  inst: Ref<Instance>,
  tables: Ref<Tables>,
  stmts: Ref<Stmt[]>,
  inIntoResponse: boolean,
  visited: Mut<Set<string>>,
  acc: Mut<BodyAnalysis>,
): void {
  const typing: Ref<Typing> = tables.typing;
  const arenas: Ref<Arenas> = tables.arenas;
  if (e.kind === "conditional") {
    classifyReturnExpr(
      e.then,
      inst,
      tables,
      stmts,
      inIntoResponse,
      visited,
      acc,
    );
    classifyReturnExpr(
      e.else,
      inst,
      tables,
      stmts,
      inIntoResponse,
      visited,
      acc,
    );
    return;
  }
  if (e.kind === "match") {
    for (const arm of e.arms) {
      if (arm.body.kind === "block") {
        const rets = collectReturnExprs(arm.body.body);
        if (rets.length === 0) acc.hasUnknown = true;
        for (const r of rets)
          classifyReturnExpr(
            r,
            inst,
            tables,
            stmts,
            inIntoResponse,
            visited,
            acc,
          );
      } else {
        classifyReturnExpr(
          arm.body,
          inst,
          tables,
          stmts,
          inIntoResponse,
          visited,
          acc,
        );
      }
    }
    return;
  }
  if (e.kind === "ident") {
    if (!visited.has(e.name)) {
      const init = findConstInit(stmts, e.name);
      if (init !== undefined) {
        visited.add(e.name);
        classifyReturnExpr(
          init!,
          inst,
          tables,
          stmts,
          inIntoResponse,
          visited,
          acc,
        );
        visited.delete(e.name);
        return;
      }
    }
    acc.hasUnknown = true;
    return;
  }
  if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Response"
    ) {
      if (callee.name === "json" && e.args.length >= 1) {
        if (e.args[0]!.kind === "spread") {
          acc.hasUnknown = true;
          return;
        }
        const statusRes: StatusResult =
          e.args.length >= 2
            ? extractInitStatus(e.args[1]!, inst, typing, stmts)
            : { kind: "known", status: 200 };
        const payload = jsonArgType(e, inst, arenas);
        if (payload === undefined) {
          acc.hasUnknown = true;
          return;
        }
        if (statusRes.kind === "known") {
          addOutcome(acc.outcomes, statusRes.status, "json", payload);
          return;
        }
        if (statusRes.kind === "thisField" && inIntoResponse) {
          acc.fieldOutcomes.push({
            field: statusRes.field,
            kind: "json",
            bodyType: payload,
          });
          return;
        }
        acc.hasUnknown = true;
        return;
      }
      if (callee.name === "redirect") {
        if (e.args.length >= 2) {
          const s = evalInt(e.args[1]!, inst, typing, stmts);
          if (s !== undefined && isHttpStatus(s!)) {
            addOutcome(acc.outcomes, s!, "empty", undefined);
            return;
          }
          acc.hasUnknown = true;
          return;
        }
        addOutcome(acc.outcomes, 302, "empty", undefined);
        return;
      }
    }
    acc.hasUnknown = true;
    return;
  }
  if (
    e.kind === "new" &&
    e.callee.kind === "ident" &&
    e.callee.name === "Response"
  ) {
    const args: Ref<Expr[] | undefined> = e.args;
    const statusRes: StatusResult =
      args !== undefined && args!.length >= 2
        ? extractInitStatus(args![1]!, inst, typing, stmts)
        : { kind: "known", status: 200 };
    let isEmptyBody = args === undefined || args!.length === 0;
    if (!isEmptyBody) {
      const a0: Ref<Expr> = args![0]!;
      isEmptyBody =
        a0.kind === "null" ||
        (a0.kind === "ident" && a0.name === "undefined") ||
        (a0.kind === "string" && a0.value === "");
    }
    if (statusRes.kind === "known") {
      if (statusRes.status === 204 && isEmptyBody) {
        addOutcome(acc.outcomes, 204, "empty", undefined);
        return;
      }
      if (inIntoResponse) {
        if (isEmptyBody) {
          addOutcome(acc.outcomes, statusRes.status, "empty", undefined);
          return;
        }
        const arg0Type =
          args !== undefined && args!.length >= 1
            ? inst.types.get(args![0]!)
            : undefined;
        if (arg0Type === "string") {
          addOutcome(acc.outcomes, statusRes.status, "text", undefined);
          return;
        }
      }
    } else if (statusRes.kind === "thisField" && inIntoResponse) {
      if (isEmptyBody) {
        acc.fieldOutcomes.push({
          field: statusRes.field,
          kind: "empty",
          bodyType: undefined,
        });
        return;
      }
      const arg0Type =
        args !== undefined && args!.length >= 1
          ? inst.types.get(args![0]!)
          : undefined;
      if (arg0Type === "string") {
        acc.fieldOutcomes.push({
          field: statusRes.field,
          kind: "text",
          bodyType: undefined,
        });
        return;
      }
    }
    acc.hasUnknown = true;
    return;
  }
  acc.hasUnknown = true;
}

// Analyzes all return paths of an Instance.
function analyzeInstanceReturns(
  tables: Ref<Tables>,
  instId: InstanceId,
  inIntoResponse: boolean,
): BodyAnalysis {
  let acc: BodyAnalysis = {
    outcomes: [],
    fieldOutcomes: [],
    hasUnknown: false,
    sawReturn: false,
  };
  const arenas: Ref<Arenas> = tables.arenas;
  const inst = arenas.instanceOf(instId);
  const stmts = statementsOf(arenas, inst);
  const rets = collectReturnExprs(stmts);
  if (rets.length === 0) {
    const b = bodyOf(arenas, inst);
    if (b.closure?.value !== undefined) {
      acc.sawReturn = true;
      let visited = new Set<string>();
      classifyReturnExpr(
        b.closure!.value!,
        inst,
        tables,
        stmts,
        inIntoResponse,
        visited,
        acc,
      );
    }
    return acc;
  }
  acc.sawReturn = true;
  for (const r of rets) {
    let visited = new Set<string>();
    classifyReturnExpr(r, inst, tables, stmts, inIntoResponse, visited, acc);
  }
  return acc;
}

// Finds which constructor parameter index initializes `this.<field>`, if any.
function constructorParamForField(
  arenas: Ref<Arenas>,
  info: Ref<ClassInfo>,
  field: string,
): usize | undefined {
  const ctorBody = arenas.bodyOf(info.constructor);
  const ctorStmts = arenas.treeOf(ctorBody.tree);
  let paramNames: string[] = [];
  for (const p of ctorBody.params) {
    paramNames.push(p.pattern.kind === "ident" ? p.pattern.name : "");
  }
  let found: usize | undefined = undefined;
  walkWhile({ of: "stmts", node: ctorStmts }, (n) => {
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "expr" &&
      n.node.kind === "assign" &&
      n.node.op === "=" &&
      n.node.target.kind === "member" &&
      n.node.target.object.kind === "this" &&
      n.node.target.name === field &&
      n.node.value.kind === "ident"
    ) {
      const idx = paramNames.indexOf(n.node.value.name);
      if (idx >= 0) found = idx as usize;
    }
    return true;
  });
  return found;
}

// Collects compile-time integer statuses passed as argument `paramIdx` to `new ErrorClass(...)`
// reachable from `instId` (following direct calls up to depth 4).
function collectErrorStatuses(
  tables: Ref<Tables>,
  instId: InstanceId,
  errType: ClassType,
  paramIdx: usize,
  depth: usize,
  seen: Mut<Set<InstanceId>>,
  statuses: Mut<i64[]>,
): void {
  if (depth > 4 || seen.has(instId)) return;
  seen.add(instId);
  const arenas: Ref<Arenas> = tables.arenas;
  const typing: Ref<Typing> = tables.typing;
  const inst = arenas.instanceOf(instId);
  const stmts = statementsOf(arenas, inst);
  walkWhile({ of: "stmts", node: stmts }, (n) => {
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (n.of === "expr" && n.node.kind === "new") {
      const t = inst.types.get(n.node);
      if (
        t === errType &&
        n.node.args !== undefined &&
        n.node.args!.length > paramIdx
      ) {
        const val = evalInt(n.node.args![paramIdx]!, inst, typing, stmts);
        if (val !== undefined && isHttpStatus(val!) && !statuses.includes(val!))
          statuses.push(val!);
      }
    } else if (n.of === "expr" && n.node.kind === "call") {
      const calleeId = inst.calls.get(n.node);
      if (calleeId !== undefined) {
        const calleeInst = arenas.instanceOf(calleeId!);
        if (calleeInst.concrete && calleeInst.retired !== true)
          collectErrorStatuses(
            tables,
            calleeId!,
            errType,
            paramIdx,
            depth + 1,
            seen,
            statuses,
          );
      }
    }
    return true;
  });
}

// Collects all thrown error Types of a handler Instance (both sync `throws` and async `future.throws`).
function thrownTypesOf(typing: Ref<Typing>, inst: Ref<Instance>): Type[] {
  let raw: Type[] = [];
  if (inst.throws !== undefined) raw.push(inst.throws!);
  if (inst.future !== undefined) {
    const f = typing.rec(inst.future!);
    if (f.throws !== undefined && !raw.includes(f.throws!)) raw.push(f.throws!);
  }
  let out: Type[] = [];
  for (const t of raw) unpackErrorTypes(typing, t, out);
  return out;
}

function unpackErrorTypes(
  typing: Ref<Typing>,
  t: Type,
  out: Mut<Type[]>,
): void {
  if (typeof t === "string") {
    if (!out.includes(t)) out.push(t);
    return;
  }
  const r = typing.rec(t);
  if (r.kind === "ref") {
    unpackErrorTypes(typing, r.to, out);
    return;
  }
  if (r.kind === "brand") {
    unpackErrorTypes(typing, r.base, out);
    return;
  }
  if (r.kind === "union") {
    for (const m of typing.membersAsWritten(t as UnionType))
      unpackErrorTypes(typing, m, out);
    return;
  }
  if (!out.includes(t)) out.push(t);
}

// Analyzes the static response shapes and statuses of a route handler, including thrown
// `IntoResponse` errors whose status is known while compiling.
export function analyzeRouteResponses(
  tables: Ref<Tables>,
  route: Ref<Route>,
): AnalyzedResponses {
  let byStatus: RouteResponse[] = [];
  let hasUnknown = false;
  const instId = findHandlerInstance(tables, route);
  if (instId === undefined) return { byStatus, hasUnknown: true };

  // When the route does not have an explicit non-Response return type, inspect its returns.
  if (route.response === undefined) {
    const bodyRes = analyzeInstanceReturns(tables, instId!, false);
    for (const o of bodyRes.outcomes) {
      if (o.kind === "json") {
        for (const t of o.types) addOutcome(byStatus, o.status, "json", t);
      } else {
        addOutcome(byStatus, o.status, o.kind, undefined);
      }
    }
    hasUnknown = bodyRes.hasUnknown || !bodyRes.sawReturn;
  }

  // Inspect thrown IntoResponse errors for compile-time known status responses.
  const arenas: Ref<Arenas> = tables.arenas;
  const typing: Ref<Typing> = tables.typing;
  const inst = arenas.instanceOf(instId!);
  for (const errType of thrownTypesOf(typing, inst)) {
    if (typeof errType === "string" || typing.kindOf(errType) !== "class")
      continue;
    const found = findIntoResponseBody(arenas, errType as ClassType);
    if (found === undefined) continue;
    const intoInstId = findBodyInstance(arenas, found!.body);
    if (intoInstId === undefined) continue;
    const errRes = analyzeInstanceReturns(tables, intoInstId!, true);
    for (const o of errRes.outcomes) {
      if (o.kind === "json") {
        for (const t of o.types) addOutcome(byStatus, o.status, "json", t);
      } else {
        addOutcome(byStatus, o.status, o.kind, undefined);
      }
    }
    const errInfo = findClassInfo(arenas, errType as ClassType);
    for (const fo of errRes.fieldOutcomes) {
      if (errInfo === undefined || found!.info.type !== errType) continue;
      const paramIdx = constructorParamForField(arenas, errInfo!, fo.field);
      if (paramIdx === undefined) continue;
      let seen = new Set<InstanceId>();
      let statuses: i64[] = [];
      collectErrorStatuses(
        tables,
        instId!,
        errType as ClassType,
        paramIdx!,
        0,
        seen,
        statuses,
      );
      for (const s of statuses) addOutcome(byStatus, s, fo.kind, fo.bodyType);
    }
  }

  byStatus.sort((a, b) =>
    a.status < b.status ? -1 : a.status > b.status ? 1 : 0,
  );
  return { byStatus, hasUnknown };
}
