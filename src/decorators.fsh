import type { Compilation } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Loaded, Module } from "./modules.fsh";
import {
  nextId,
  renumberExpr,
  renumberStmt,
  renumberStmts,
  Rewrites,
  walk,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import type {
  ClassMember,
  ClassNode,
  Declarator,
  Expr,
  Func,
  Modifier,
  ObjectProp,
  Param,
  Pattern,
  PropertyName,
  Span,
  Stmt,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneParam,
  clonePattern,
  cloneStmt,
  cloneStmts,
  cloneTypeNode,
  rebuiltClassMember,
  rebuiltExpr,
  rebuiltStmts,
} from "./rebuild.fsh";
import { forEachChild } from "./walk.fsh";
import { markGenerated } from "./warnings.fsh";

// TC39 / TypeScript 5 standard decorator functions: plain `(value, context) => ...` functions
// (and decorator factories returning them) run at compile time beside Fish macro decorators.
// Method (and getter/setter), field, and class decorators are lowered directly to static Fish
// code; decorators needing runtime reflection (`context.access`, `context.metadata`,
// `context.addInitializer`, `value.prototype`, `Reflect`, `Object.defineProperty`, or dynamic
// decorator expressions) are refused at compile time.

export type Tc39Callable = {
  params: Param[];
  body: Expr | Stmt[];
  start: usize;
  end: usize;
  name: string;
};

export type Tc39Prepared = {
  decorator: Expr;
  callable: Tc39Callable;
  isFactoryCall: boolean;
  callArgs: Expr[];
  defStarts: usize[];
  localNames: string[];
};

export type Tc39Context = {
  kind: "method" | "getter" | "setter" | "field" | "class";
  name: string;
  isStatic: boolean;
  isPrivate: boolean;
};

// A top-level statement's declaration, unwrapping `export`.
function declOfStmt(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "export") return s.body;
  return s;
}

// A name without the linker's `-fshN` suffix.
function bareName(name: string): string {
  return name.replace(/-fsh\d+$/, "");
}

// Whether a declaration and placement can take a TC39 decorator.
export function isTc39Placement(decl: Ref<Stmt>, where: string): boolean {
  return decl.kind === "class" && (where === "own" || where === "member");
}

// Finds the original unlinked statement in `loaded.modules` matching `start`.
function findOriginalByStart(
  loaded: Ref<Loaded>,
  start: usize,
): Ref<Stmt> | undefined {
  for (const m of loaded.modules) {
    for (const s of m.statements) {
      const d = declOfStmt(s);
      if (s.start === start || d.start === start) return d;
    }
  }
  return undefined;
}

// Finds the linked statement in `program` declaring `name`.
function findLinkedDecl(
  program: Ref<Stmt[]>,
  name: string,
): Ref<Stmt> | undefined {
  for (let i: usize = 0; i < program.length; i++) {
    const d = declOfStmt(program[i]!);
    if (d.kind === "function" && d.name === name) return declOfStmt(program[i]!);
    if (d.kind === "let") {
      for (const x of d.declarations) {
        if (x.target.kind === "ident" && x.target.name === name)
          return declOfStmt(program[i]!);
      }
    }
    if (
      (d.kind === "class" && d.name === name) ||
      (d.kind === "enum" && d.name === name) ||
      (d.kind === "typeAlias" && d.name === name) ||
      (d.kind === "interface" && d.name === name)
    )
      return declOfStmt(program[i]!);
  }
  return undefined;
}

// Extracts a callable from an expression (arrow or function expression).
function callableFromExpr(
  e: Ref<Expr>,
  fallbackName: string,
): Tc39Callable | undefined {
  if (e.kind === "arrow") {
    return {
      params: e.params.map((p) => cloneParam(p)),
      body: Array.isArray(e.body) ? cloneStmts(e.body) : cloneExpr(e.body),
      start: e.start,
      end: e.end,
      name: fallbackName,
    };
  }
  if (e.kind === "function") {
    return {
      params: e.params.map((p) => cloneParam(p)),
      body: cloneStmts(e.body),
      start: e.start,
      end: e.end,
      name: e.name ?? fallbackName,
    };
  }
  return undefined;
}

// Extracts a callable from an unlinked top-level declaration.
function callableFromDecl(
  decl: Ref<Stmt>,
  wantName: string,
): Tc39Callable | undefined {
  if (
    decl.kind === "function" &&
    !decl.macro &&
    decl.lint !== true &&
    decl.body !== undefined
  ) {
    return {
      params: decl.params.map((p) => cloneParam(p)),
      body: cloneStmts(decl.body),
      start: decl.start,
      end: decl.end,
      name: decl.name,
    };
  }
  if (decl.kind === "let") {
    for (const x of decl.declarations) {
      if (
        x.target.kind === "ident" &&
        x.target.name === wantName &&
        x.init !== undefined
      )
        return callableFromExpr(x.init, wantName);
    }
  }
  return undefined;
}

// Extracts a callable from a property on a `const obj = { prop: ... }` object literal.
function callableFromObjectProp(
  decl: Ref<Stmt>,
  objName: string,
  propName: string,
): Tc39Callable | undefined {
  if (decl.kind !== "let") return undefined;
  for (const x of decl.declarations) {
    if (
      x.target.kind !== "ident" ||
      x.target.name !== objName ||
      x.init === undefined ||
      x.init.kind !== "object"
    )
      continue;
    for (const p of x.init.props) {
      if (p.kind === "property" && p.key === propName)
        return callableFromExpr(p.value, `${objName}.${propName}`);
      if (p.kind === "method" && p.key === propName) {
        return {
          params: p.params.map((param) => cloneParam(param)),
          body: cloneStmts(p.body),
          start: p.start,
          end: p.end,
          name: `${objName}.${propName}`,
        };
      }
    }
  }
  return undefined;
}

// Attempts to resolve a decorator expression as a TC39 decorator function (or factory).
// Returns `undefined` when the decorator names an unknown identifier so the caller can fall
// through to the existing macro diagnostic with did-you-mean hints.
/** @throws {CompileError} */
export function resolveTc39(
  written: Ref<Expr>,
  linked: Ref<Expr>,
  decl: Ref<Stmt>,
  where: string,
  program: Ref<Stmt[]>,
  loaded: Ref<Loaded>,
): Tc39Prepared | undefined {
  const isCall = linked.kind === "call";
  const targetExpr: Ref<Expr> = linked.kind === "call" ? linked.callee : linked;
  const writtenTarget: Ref<Expr> =
    written.kind === "call" ? written.callee : written;
  const callArgs: Expr[] =
    written.kind === "call" ? written.args.map((a) => cloneExpr(a)) : [];

  let callable: Tc39Callable | undefined = undefined;
  let defStarts: usize[] = [];
  let localNames: string[] = [];

  if (targetExpr.kind === "ident") {
    const found = findLinkedDecl(program, targetExpr.name);
    if (found === undefined) return undefined;
    // Macro and lint functions are handled by the macro/lint pipeline.
    if (found.kind === "function" && (found.macro || found.lint === true))
      return undefined;
    const orig = findOriginalByStart(loaded, found.start);
    const localName =
      writtenTarget.kind === "ident"
        ? writtenTarget.name
        : bareName(targetExpr.name);
    if (orig !== undefined) {
      const wantName = bareName(targetExpr.name);
      callable = callableFromDecl(orig, wantName);
      if (callable !== undefined) {
        defStarts.push(orig.start);
        localNames.push(localName);
      }
    }
    if (callable === undefined) {
      if (!isTc39Placement(decl, where)) return undefined;
      throw catalogued(
        "E1104",
        "decorators.notCallable",
        [localName],
        written.start,
        written.end,
      );
    }
  } else if (
    targetExpr.kind === "member" &&
    targetExpr.object.kind === "ident"
  ) {
    const found = findLinkedDecl(program, targetExpr.object.name);
    if (found === undefined) {
      if (!isTc39Placement(decl, where)) return undefined;
      throw catalogued(
        "E1104",
        "decorators.dynamic",
        [],
        written.start,
        written.end,
      );
    }
    const orig = findOriginalByStart(loaded, found.start);
    const objBare = bareName(targetExpr.object.name);
    if (orig !== undefined) {
      callable = callableFromObjectProp(orig, objBare, targetExpr.name);
      if (callable !== undefined) {
        defStarts.push(orig.start);
        if (
          writtenTarget.kind === "member" &&
          writtenTarget.object.kind === "ident"
        )
          localNames.push(writtenTarget.object.name);
      }
    }
    if (callable === undefined) {
      if (!isTc39Placement(decl, where)) return undefined;
      throw catalogued(
        "E1104",
        "decorators.notCallable",
        [`${objBare}.${targetExpr.name}`],
        written.start,
        written.end,
      );
    }
  } else if (
    writtenTarget.kind === "arrow" ||
    writtenTarget.kind === "function"
  ) {
    callable = callableFromExpr(writtenTarget, "decorator");
  } else {
    if (!isTc39Placement(decl, where)) return undefined;
    throw catalogued(
      "E1104",
      "decorators.dynamic",
      [],
      written.start,
      written.end,
    );
  }

  if (callable === undefined) return undefined;

  if (!isTc39Placement(decl, where)) {
    throw catalogued(
      "E1104",
      "decorators.target",
      [callable.name],
      written.start,
      written.end,
    );
  }

  return {
    decorator: cloneExpr(written),
    callable,
    isFactoryCall: isCall,
    callArgs,
    defStarts,
    localNames,
  };
}

// Applies one TC39 decorator to a class or a class member and returns the resulting top-level
// statement(s).
/** @throws {CompileError | Error} */
export function applyTc39(
  compilation: Mut<Compilation>,
  decl: Ref<Stmt>,
  exported: boolean,
  where: string,
  memberIndex: usize,
  prep: Ref<Tc39Prepared>,
): Stmt[] {
  const at: Span = { start: prep.decorator.start, end: prep.decorator.end };
  if (decl.kind !== "class") {
    throw catalogued(
      "E1104",
      "decorators.target",
      [prep.callable.name],
      at.start,
      at.end,
    );
  }

  let out: Stmt[];
  if (where === "own") {
    out = applyClassDecorator(compilation, decl, prep, at);
  } else if (where === "member") {
    if (memberIndex >= decl.members.length)
      throw new Error("internal error: decorator member index out of bounds");
    const m: Ref<ClassMember> = decl.members[memberIndex]!;
    if (m.kind === "method" || m.kind === "get" || m.kind === "set") {
      out = applyMethodDecorator(compilation, decl, memberIndex, prep, at);
    } else if (m.kind === "field") {
      out = applyFieldDecorator(compilation, decl, memberIndex, prep, at);
    } else {
      throw catalogued(
        "E1104",
        "decorators.memberTarget",
        [prep.callable.name, m.kind],
        at.start,
        at.end,
      );
    }
  } else {
    throw catalogued(
      "E1104",
      "decorators.target",
      [prep.callable.name],
      at.start,
      at.end,
    );
  }

  // Re-wrap with `export` if the original declaration was exported.
  // When a class decorator emits `[baseClass, wrapperClass]`, only the wrapper class keeps export.
  if (!exported) return out;
  const lastIdx = out.length - 1;
  let wrapped: Stmt[] = [];
  for (let i: usize = 0; i < out.length; i++) {
    const s: Ref<Stmt> = out[i]!;
    if (i === lastIdx) {
      const start = s.start;
      const end = s.end;
      wrapped.push({
        id: nextId(compilation.ids),
        kind: "export",
        body: cloneStmt(s),
        start,
        end,
      });
    } else {
      wrapped.push(cloneStmt(s));
    }
  }
  return wrapped;
}

// Result of unwrapping a factory (if any) and inspecting the decorator function body.
type UnwrappedDecorator = {
  prelude: Stmt[];
  valueName: string | undefined;
  contextName: string | undefined;
  returned: Expr | undefined;
};

// Unwraps a decorator factory call (if `prep.isFactoryCall`), validates arity and runtime
// reflection rules, substitutes `context.*` fields, and extracts the returned expression and
// any leading statements.
/** @throws {CompileError} */
function unwrapDecorator(
  ids: Mut<Ids>,
  prep: Ref<Tc39Prepared>,
  ctx: Ref<Tc39Context>,
  at: Ref<Span>,
): UnwrappedDecorator {
  let prelude: Stmt[] = [];
  let dec: Tc39Callable = {
    params: prep.callable.params.map((p) => cloneParam(p)),
    body: Array.isArray(prep.callable.body)
      ? cloneStmts(prep.callable.body)
      : cloneExpr(prep.callable.body),
    start: prep.callable.start,
    end: prep.callable.end,
    name: prep.callable.name,
  };

  if (prep.isFactoryCall) {
    // Check factory arity.
    let minArgs: usize = 0;
    let hasRest = false;
    for (const p of dec.params) {
      if (p.rest) {
        hasRest = true;
        break;
      }
      if (p.default === undefined && !p.optional) minArgs++;
    }
    const given = prep.callArgs.length;
    if (given < minArgs || (!hasRest && given > dec.params.length)) {
      throw catalogued(
        "E1104",
        "decorators.factoryArgs",
        [dec.name, `${minArgs}`, `${given}`],
        at.start,
        at.end,
      );
    }

    // Bind factory parameters as `const` declarations in `prelude`.
    for (let i: usize = 0; i < dec.params.length; i++) {
      const p: Ref<Param> = dec.params[i]!;
      let initExpr: Expr;
      if (p.rest) {
        let restElems: Extract<Expr, { kind: "array" }>["elements"] = [];
        for (let k = i; k < prep.callArgs.length; k++)
          restElems.push(cloneExpr(prep.callArgs[k]!));
        initExpr = makeArrayExpr(ids, restElems, at);
      } else if (i < prep.callArgs.length) {
        initExpr = cloneExpr(prep.callArgs[i]!);
      } else if (p.default !== undefined) {
        initExpr = cloneExpr(p.default);
      } else {
        initExpr = {
          id: nextId(ids),
          kind: "ident",
          name: "undefined",
          start: at.start,
          end: at.end,
        };
      }
      prelude.push(makeConst(ids, clonePattern(p.pattern), p.type, initExpr, at));
    }

    // Refuse runtime reflection inside the factory body too.
    checkGeneralReflection(dec.body, at);

    // Extract the returned decorator function from the factory body.
    const extracted = extractReturn(dec.body, prelude, at);
    if (extracted === undefined) {
      throw catalogued(
        "E1104",
        "decorators.factoryReturn",
        [dec.name],
        at.start,
        at.end,
      );
    }
    const inner = callableFromExpr(extracted, dec.name);
    if (inner === undefined) {
      throw catalogued(
        "E1104",
        "decorators.factoryReturn",
        [dec.name],
        at.start,
        at.end,
      );
    }
    dec = inner;
  }

  // Validate decorator signature: at most 2 required parameters `(value, context)`.
  let requiredDecParams: usize = 0;
  for (const p of dec.params) {
    if (p.rest) break;
    if (p.default === undefined && !p.optional) requiredDecParams++;
  }
  if (requiredDecParams > 2) {
    throw catalogued(
      "E1104",
      "decorators.signature",
      [dec.name, `${requiredDecParams}`],
      at.start,
      at.end,
    );
  }

  const valueParam: Ref<Param> | undefined =
    dec.params.length >= 1 ? dec.params[0]! : undefined;
  const contextParam: Ref<Param> | undefined =
    dec.params.length >= 2 ? dec.params[1]! : undefined;

  const valueName =
    valueParam !== undefined && valueParam.pattern.kind === "ident"
      ? valueParam.pattern.name
      : undefined;
  const contextName =
    contextParam !== undefined && contextParam.pattern.kind === "ident"
      ? contextParam.pattern.name
      : undefined;

  // Check destructured context pattern for forbidden reflection keys.
  if (contextParam !== undefined && contextParam.pattern.kind === "object") {
    for (const prop of contextParam.pattern.props) {
      const k: Ref<PropertyName> = prop.key;
      if (
        typeof k === "string" &&
        (k === "access" || k === "metadata" || k === "addInitializer")
      ) {
        throw catalogued(
          "E1104",
          "decorators.reflection",
          [`context.${k}`],
          at.start,
          at.end,
        );
      }
    }
  }

  // Check decorator body for runtime reflection.
  checkReflection(dec.body, valueName, contextName, at);

  // Substitute `context.kind`, `context.name`, `context.static`, `context.private` with literals.
  let body: Expr | Stmt[] = dec.body;
  if (contextName !== undefined) {
    body = substituteContextProps(ids, body, contextName, ctx, at);
    // If `contextName` is still referenced as a whole object, bind it as a `const` in `prelude`.
    if (isNameReferenced(body, contextName)) {
      const ctxPat: Pattern = {
        id: nextId(ids),
        kind: "ident",
        name: contextName,
        start: at.start,
        end: at.end,
      };
      const ctxObj = makeContextObject(ids, ctx, at);
      prelude.push(makeConst(ids, ctxPat, undefined, ctxObj, at));
    }
  } else if (
    contextParam !== undefined &&
    contextParam.pattern.kind !== "wildcard"
  ) {
    const ctxObj = makeContextObject(ids, ctx, at);
    prelude.push(
      makeConst(ids, clonePattern(contextParam.pattern), undefined, ctxObj, at),
    );
  }

  // Extract the returned expression (folding constant `if`s and compile-time `panic`s).
  const returned = extractReturn(body, prelude, at);

  return { prelude, valueName, contextName, returned };
}

// Builds the compile-time `context` object literal expression.
function makeContextObject(
  ids: Mut<Ids>,
  ctx: Ref<Tc39Context>,
  at: Ref<Span>,
): Expr {
  let props: ObjectProp[] = [
    {
      id: nextId(ids),
      kind: "property",
      key: "kind",
      value: {
        id: nextId(ids),
        kind: "string",
        value: ctx.kind,
        start: at.start,
        end: at.end,
      },
      start: at.start,
      end: at.end,
    },
    {
      id: nextId(ids),
      kind: "property",
      key: "name",
      value: {
        id: nextId(ids),
        kind: "string",
        value: ctx.name,
        start: at.start,
        end: at.end,
      },
      start: at.start,
      end: at.end,
    },
  ];
  if (ctx.kind !== "class") {
    props.push({
      id: nextId(ids),
      kind: "property",
      key: "static",
      value: {
        id: nextId(ids),
        kind: "bool",
        value: ctx.isStatic,
        start: at.start,
        end: at.end,
      },
      start: at.start,
      end: at.end,
    });
    props.push({
      id: nextId(ids),
      kind: "property",
      key: "private",
      value: {
        id: nextId(ids),
        kind: "bool",
        value: ctx.isPrivate,
        start: at.start,
        end: at.end,
      },
      start: at.start,
      end: at.end,
    });
  }
  return {
    id: nextId(ids),
    kind: "object",
    props,
    start: at.start,
    end: at.end,
  };
}

// Builds an array literal expression.
function makeArrayExpr(
  ids: Mut<Ids>,
  elements: Extract<Expr, { kind: "array" }>["elements"],
  at: Ref<Span>,
): Expr {
  return {
    id: nextId(ids),
    kind: "array" as const,
    elements,
    start: at.start,
    end: at.end,
  };
}

// Builds a `const <target>[: type] = <init>;` statement.
function makeConst(
  ids: Mut<Ids>,
  target: Pattern,
  type: Ref<TypeNode | undefined>,
  init: Expr,
  at: Ref<Span>,
): Stmt {
  const decl: Declarator = {
    id: nextId(ids),
    target,
    type: type !== undefined ? cloneTypeNode(type) : undefined,
    init,
    start: at.start,
    end: at.end,
  };
  return {
    id: nextId(ids),
    kind: "let",
    keyword: "const",
    declarations: [decl],
    start: at.start,
    end: at.end,
  };
}

// Checks for reflection APIs that never depend on `value`/`context` names.
/** @throws {CompileError} */
function checkGeneralReflection(
  body: Ref<Expr | Stmt[]>,
  at: Ref<Span>,
): void {
  checkReflection(body, undefined, undefined, at);
}

// Refuses runtime reflection patterns inside a decorator or factory body.
/** @throws {CompileError} */
function checkReflection(
  body: Ref<Expr | Stmt[]>,
  valueName: string | undefined,
  contextName: string | undefined,
  at: Ref<Span>,
): void {
  const root: AnyNode = Array.isArray(body)
    ? { of: "stmts", node: body }
    : { of: "expr", node: body };
  let found: string | undefined = undefined;
  walk(root, (n) => {
    if (found !== undefined) return;
    if (n.of !== "expr") return;
    const e = n.node;
    if (e.kind === "member" && e.object.kind === "ident") {
      if (contextName !== undefined && e.object.name === contextName) {
        if (
          e.name === "access" ||
          e.name === "metadata" ||
          e.name === "addInitializer"
        ) {
          found = `context.${e.name}`;
          return;
        }
      }
      if (valueName !== undefined && e.object.name === valueName) {
        if (e.name === "prototype") {
          found = "value.prototype";
          return;
        }
      }
      if (e.object.name === "Reflect") {
        found = `Reflect.${e.name}`;
        return;
      }
      if (
        e.object.name === "Object" &&
        (e.name === "defineProperty" ||
          e.name === "defineProperties" ||
          e.name === "setPrototypeOf" ||
          e.name === "getOwnPropertyDescriptor" ||
          e.name === "getPrototypeOf")
      ) {
        found = `Object.${e.name}`;
        return;
      }
      if (e.object.name === "Symbol" && e.name === "metadata") {
        found = "Symbol.metadata";
        return;
      }
    }
    if (
      e.kind === "index" &&
      e.object.kind === "ident" &&
      contextName !== undefined &&
      e.object.name === contextName
    ) {
      found = "computed property access on decorator context";
    }
  });
  const foundRef = found;
  if (foundRef !== undefined) {
    throw catalogued("E1104", "decorators.reflection", [foundRef], at.start, at.end);
  }
}

function visitContextProps(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  n: AnyNode,
  contextName: string,
  ctx: Ref<Tc39Context>,
  at: Ref<Span>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (
      e.kind === "member" &&
      e.object.kind === "ident" &&
      e.object.name === contextName
    ) {
      if (e.name === "kind") {
        rewrites.replace(e, {
          id: nextId(ids),
          kind: "string",
          value: ctx.kind,
          start: at.start,
          end: at.end,
        });
        return;
      }
      if (e.name === "name") {
        rewrites.replace(e, {
          id: nextId(ids),
          kind: "string",
          value: ctx.name,
          start: at.start,
          end: at.end,
        });
        return;
      }
      if (e.name === "static" && ctx.kind !== "class") {
        rewrites.replace(e, {
          id: nextId(ids),
          kind: "bool",
          value: ctx.isStatic,
          start: at.start,
          end: at.end,
        });
        return;
      }
      if (e.name === "private" && ctx.kind !== "class") {
        rewrites.replace(e, {
          id: nextId(ids),
          kind: "bool",
          value: ctx.isPrivate,
          start: at.start,
          end: at.end,
        });
        return;
      }
    }
    if (
      (e.kind === "arrow" || e.kind === "function") &&
      paramsBindName(e.params, contextName)
    )
      return;
  }
  forEachChild(n, (c) =>
    visitContextProps(ids, rewrites, c, contextName, ctx, at),
  );
}

// Substitutes `<contextName>.kind`, `.name`, `.static`, `.private` with literal expressions.
function substituteContextProps(
  ids: Mut<Ids>,
  body: Expr | Stmt[],
  contextName: string,
  ctx: Ref<Tc39Context>,
  at: Ref<Span>,
): Expr | Stmt[] {
  let rewrites = new Rewrites();
  if (Array.isArray(body)) {
    let list = body;
    visitContextProps(ids, rewrites, { of: "stmts", node: list }, contextName, ctx, at);
    if (!rewrites.isEmpty()) rebuiltStmts(list, rewrites);
    return list;
  }
  visitContextProps(ids, rewrites, { of: "expr", node: body }, contextName, ctx, at);
  return rewrites.isEmpty() ? body : rebuiltExpr(body, rewrites);
}

// Whether a parameter list binds `name`.
function paramsBindName(params: Ref<Param[]>, name: string): boolean {
  for (const p of params) if (patternBindsName(p.pattern, name)) return true;
  return false;
}

function patternBindsName(p: Ref<Pattern | undefined>, name: string): boolean {
  if (p === undefined) return false;
  if (p.kind === "ident") return p.name === name;
  if (p.kind === "default") return patternBindsName(p.target, name);
  if (p.kind === "object") {
    for (const prop of p.props)
      if (patternBindsName(prop.value, name)) return true;
    return patternBindsName(p.rest, name);
  }
  if (p.kind === "array") {
    for (const elem of p.elements)
      if (patternBindsName(elem, name)) return true;
    return patternBindsName(p.rest, name);
  }
  return false;
}

// Whether an identifier `name` is referenced anywhere in `body`.
function isNameReferenced(body: Ref<Expr | Stmt[]>, name: string): boolean {
  const root: AnyNode = Array.isArray(body)
    ? { of: "stmts", node: body }
    : { of: "expr", node: body };
  let seen = false;
  walk(root, (n) => {
    if (seen) return;
    if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name)
      seen = true;
  });
  return seen;
}

// Evaluates simple constant boolean expressions (for compile-time `if (context.static)` etc.).
function evalConstBool(e: Ref<Expr>): boolean | undefined {
  if (e.kind === "bool") return e.value;
  if (e.kind === "unary" && e.op === "!") {
    const inner = evalConstBool(e.operand);
    return inner !== undefined ? !inner : undefined;
  }
  if (e.kind === "binary") {
    if (e.op === "&&") {
      const l = evalConstBool(e.left);
      if (l === false) return false;
      const r = evalConstBool(e.right);
      if (l === true) return r;
      return undefined;
    }
    if (e.op === "||") {
      const l = evalConstBool(e.left);
      if (l === true) return true;
      const r = evalConstBool(e.right);
      if (l === false) return r;
      return undefined;
    }
    if (e.op === "===" || e.op === "!==") {
      const eq = evalConstEq(e.left, e.right);
      if (eq !== undefined) return e.op === "===" ? eq : !eq;
    }
  }
  if (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    e.callee.object.kind === "string" &&
    e.args.length === 1
  ) {
    const arg0: Ref<Expr> = e.args[0]!;
    if (arg0.kind === "string") {
      if (e.callee.name === "startsWith")
        return e.callee.object.value.startsWith(arg0.value);
      if (e.callee.name === "endsWith")
        return e.callee.object.value.endsWith(arg0.value);
      if (e.callee.name === "includes")
        return e.callee.object.value.includes(arg0.value);
    }
  }
  return undefined;
}

function evalConstEq(l: Ref<Expr>, r: Ref<Expr>): boolean | undefined {
  if (l.kind === "string" && r.kind === "string") return l.value === r.value;
  if (l.kind === "bool" && r.kind === "bool") return l.value === r.value;
  if (l.kind === "int" && r.kind === "int") return l.value === r.value;
  if (
    l.kind === "member" &&
    l.object.kind === "string" &&
    l.name === "length" &&
    r.kind === "int"
  )
    return BigInt(l.object.value.length) === r.value;
  return undefined;
}

// Extracts the returned expression from a decorator/factory body, appending leading statements
// to `prelude`. Constant `if` conditions are folded at compile time, and a `panic("...")` in a
// taken compile-time branch surfaces as a compile-time error.
/** @throws {CompileError} */
function extractReturn(
  body: Ref<Expr | Stmt[]>,
  prelude: Mut<Stmt[]>,
  at: Ref<Span>,
): Expr | undefined {
  if (!Array.isArray(body)) {
    if (body.kind === "ident" && body.name === "undefined") return undefined;
    return cloneExpr(body);
  }
  return extractReturnFromStmts(body, prelude, at);
}

/** @throws {CompileError} */
function extractReturnFromStmts(
  stmts: Ref<Stmt[]>,
  prelude: Mut<Stmt[]>,
  at: Ref<Span>,
): Expr | undefined {
  for (const s of stmts) {
    if (s.kind === "return") {
      if (s.value === undefined) return undefined;
      if (s.value.kind === "ident" && s.value.name === "undefined")
        return undefined;
      return cloneExpr(s.value);
    }
    if (s.kind === "if") {
      const cond = evalConstBool(s.cond);
      if (cond === true) {
        const res = extractReturnFromStmts(s.then, prelude, at);
        if (res !== undefined) return res;
        continue;
      }
      if (cond === false) {
        if (s.else !== undefined) {
          const res = extractReturnFromStmts(s.else, prelude, at);
          if (res !== undefined) return res;
        }
        continue;
      }
    }
    if (
      s.kind === "expr" &&
      s.expr.kind === "call" &&
      s.expr.callee.kind === "ident" &&
      s.expr.callee.name === "panic" &&
      s.expr.args.length === 1
    ) {
      const arg0: Ref<Expr> = s.expr.args[0]!;
      if (arg0.kind === "string") {
        throw new CompileError("E1104", arg0.value, at.start, at.end);
      }
    }
    prelude.push(cloneStmt(s));
  }
  return undefined;
}

// A member's string name for `context.name` and generated helper names.
function propertyNameText(name: Ref<PropertyName>): string {
  return typeof name === "string" ? name : "";
}

// Sanitizes a member name for use inside a generated identifier.
function safeIdent(name: string): string {
  const cleaned = name.replace(/[^A-Za-z0-9_]/g, "_");
  return cleaned.length > 0 ? cleaned : "m";
}

// Applies a TC39 method / getter / setter decorator.
/** @throws {CompileError} */
function applyMethodDecorator(
  compilation: Mut<Compilation>,
  cls: Ref<ClassNode & { kind: "class" }>,
  memberIndex: usize,
  prep: Ref<Tc39Prepared>,
  at: Ref<Span>,
): Stmt[] {
  const m: Ref<ClassMember> = cls.members[memberIndex]!;
  if (m.kind !== "method" && m.kind !== "get" && m.kind !== "set")
    throw catalogued(
      "E1104",
      "decorators.memberTarget",
      [prep.callable.name, m.kind],
      at.start,
      at.end,
    );
  if (m.body === undefined) {
    throw catalogued(
      "E1104",
      "decorators.noBody",
      [prep.callable.name],
      at.start,
      at.end,
    );
  }

  const mName = propertyNameText(m.name);
  const isStatic = m.modifiers.includes("static");
  const isPrivate =
    m.modifiers.includes("private") || mName.startsWith("#");
  const ctxKind: "method" | "getter" | "setter" | "field" | "class" =
    m.kind === "get" ? "getter" : m.kind === "set" ? "setter" : "method";
  const ctx: Tc39Context = {
    kind: ctxKind,
    name: mName,
    isStatic,
    isPrivate,
  };

  const unwrapped = unwrapDecorator(compilation.ids, prep, ctx, at);
  const ret = unwrapped.returned;

  // No replacement returned (or `return value`): keep method body, prepend any prelude, strip decorator.
  if (
    ret === undefined ||
    (ret.kind === "ident" &&
      unwrapped.valueName !== undefined &&
      ret.name === unwrapped.valueName)
  ) {
    let members: ClassMember[] = [];
    for (let i: usize = 0; i < cls.members.length; i++) {
      if (i !== memberIndex) {
        members.push(cloneClassMember(cls.members[i]!));
        continue;
      }
      const nextDecs = m.decorators.slice(0, -1);
      const nextBody =
        unwrapped.prelude.length > 0
          ? [
              ...renumberStmts(cloneStmts(unwrapped.prelude), () =>
                nextId(compilation.ids),
              ),
              ...cloneStmts(m.body!),
            ]
          : cloneStmts(m.body!);
      members.push(withMemberBodyAndDecorators(m, nextBody, nextDecs));
    }
    return [
      {
        ...cls,
        id: nextId(compilation.ids),
        members,
      },
    ];
  }

  const wrapper = callableFromExpr(ret, prep.callable.name);
  if (wrapper === undefined) {
    throw catalogued(
      "E1104",
      "decorators.methodReturn",
      [prep.callable.name],
      at.start,
      at.end,
    );
  }

  // Extract original method into a private helper method on the same class.
  const helperName = `__dec_${safeIdent(mName)}_${compilation.counts.expansions++}`;
  let helperMods: Modifier[] = ["private"];
  if (isStatic) helperMods.push("static");
  if (m.modifiers.includes("async")) helperMods.push("async");

  const noDecs: Expr[] = [];
  let helperTypeParams: TypeParam[] = [];
  if (m.kind === "method") {
    for (const tp of m.typeParams) helperTypeParams.push({ ...tp });
  }
  const helper: ClassMember = {
    id: nextId(compilation.ids),
    kind: "method" as const,
    modifiers: helperMods,
    decorators: noDecs,
    name: helperName,
    optional: false,
    generator: m.kind === "method" ? m.generator : false,
    typeParams: helperTypeParams,
    params: m.params.map((p): Param => {
      const emptyDecs: Expr[] = [];
      return {
        ...cloneParam(p),
        decorators: emptyDecs,
      };
    }),
    returnType: m.returnType !== undefined ? cloneTypeNode(m.returnType!) : undefined,
    throws: m.throws !== undefined ? cloneTypeNode(m.throws!) : undefined,
    body: cloneStmts(m.body!),
    start: m.start,
    end: m.end,
  };

  // Determine the non-`this` parameters of the original method.
  let methodParamNames: string[] = [];
  for (const p of m.params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    if (p.pattern.kind === "ident") methodParamNames.push(p.pattern.name);
  }

  // Determine the non-`this` parameters of the wrapper.
  let wrapperParams: Param[] = [];
  for (const p of wrapper.params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    wrapperParams.push(cloneParam(p));
  }

  let restParamName: string | undefined = undefined;
  let paramRenames = new Map<string, string>();
  if (wrapperParams.length === 1 && wrapperParams[0]!.rest) {
    const pat: Ref<Pattern> = wrapperParams[0]!.pattern;
    if (pat.kind === "ident") restParamName = pat.name;
  } else {
    for (let i: usize = 0; i < wrapperParams.length && i < methodParamNames.length; i++) {
      const pat: Ref<Pattern> = wrapperParams[i]!.pattern;
      if (pat.kind === "ident" && pat.name !== methodParamNames[i]!) {
        paramRenames.set(pat.name, methodParamNames[i]!);
      }
    }
  }

  // Convert wrapper body to statements.
  const retType: Ref<TypeNode | undefined> = m.returnType;
  const isVoidReturn =
    m.kind === "set" ||
    (retType !== undefined &&
      retType.kind === "ref" &&
      retType.name === "void");
  let wrapperStmts: Stmt[];
  if (Array.isArray(wrapper.body)) {
    wrapperStmts = cloneStmts(wrapper.body);
  } else if (isVoidReturn) {
    wrapperStmts = [
      {
        id: nextId(compilation.ids),
        kind: "expr",
        expr: cloneExpr(wrapper.body),
        start: at.start,
        end: at.end,
      },
    ];
  } else {
    wrapperStmts = [
      {
        id: nextId(compilation.ids),
        kind: "return",
        value: cloneExpr(wrapper.body),
        start: at.start,
        end: at.end,
      },
    ];
  }

  // Rewrite `value.call(this, ...args)`, `value.apply(this, args)`, `value(...args)`,
  // `value.call(recv, a, b)`, and `value(a, b)` into direct calls to the helper method.
  const className = cls.name ?? "";
  if (unwrapped.valueName !== undefined) {
    rewriteValueCalls(
      compilation.ids,
      wrapperStmts,
      unwrapped.valueName,
      helperName,
      isStatic,
      className,
      restParamName,
      methodParamNames,
      at,
    );
  }

  // Rename explicit wrapper parameter names to match the method's parameter names.
  if (paramRenames.size > 0) {
    renameIdentsInStmts(compilation.ids, wrapperStmts, paramRenames);
  }

  // Combine prelude + rewritten wrapper body and renumber all new nodes.
  let combined: Stmt[] = [...unwrapped.prelude, ...wrapperStmts];
  combined = renumberStmts(combined, () => nextId(compilation.ids));

  let members: ClassMember[] = [];
  for (let i: usize = 0; i < cls.members.length; i++) {
    if (i !== memberIndex) {
      members.push(cloneClassMember(cls.members[i]!));
      continue;
    }
    const nextDecs = m.decorators.slice(0, -1);
    members.push(withMemberBodyAndDecorators(m, cloneStmts(combined), nextDecs));
  }
  const helperRenumbered = renumberClassMember(helper, () =>
    nextId(compilation.ids),
  );
  markGenerated(
    compilation.generated,
    { of: "classMember", node: helperRenumbered },
    {
      site: { macro: `@${prep.callable.name}`, start: at.start, end: at.end },
      own: { start: cls.start, end: cls.end },
    },
  );
  members.push(helperRenumbered);

  return [
    {
      ...cls,
      id: nextId(compilation.ids),
      members,
    },
  ];
}

function makeCallRecv(
  ids: Mut<Ids>,
  isStatic: boolean,
  className: string,
  given: Expr | undefined,
  at: Ref<Span>,
): Expr {
  if (isStatic && className.length > 0) {
    return {
      id: nextId(ids),
      kind: "ident",
      name: className,
      start: at.start,
      end: at.end,
    };
  }
  if (given !== undefined) return given;
  return {
    id: nextId(ids),
    kind: "this",
    start: at.start,
    end: at.end,
  };
}

function expandWrappedArgs(
  ids: Mut<Ids>,
  rawArgs: Ref<Expr[]>,
  restParamName: string | undefined,
  methodParamNames: Ref<string[]>,
  at: Ref<Span>,
): Expr[] {
  let out: Expr[] = [];
  for (const a of rawArgs) {
    if (
      restParamName !== undefined &&
      a.kind === "spread" &&
      a.value.kind === "ident" &&
      a.value.name === restParamName
    ) {
      for (const pName of methodParamNames) {
        out.push({
          id: nextId(ids),
          kind: "ident",
          name: pName,
          start: at.start,
          end: at.end,
        });
      }
    } else {
      out.push(cloneExpr(a));
    }
  }
  return out;
}

// Rewrites calls to `value` inside a method decorator's wrapper body into direct calls to
// `this.<helperName>(...)` (or `<className>.<helperName>(...)` for static methods).
function rewriteValueCalls(
  ids: Mut<Ids>,
  stmts: Mut<Stmt[]>,
  valueName: string,
  helperName: string,
  isStatic: boolean,
  className: string,
  restParamName: string | undefined,
  methodParamNames: Ref<string[]>,
  at: Ref<Span>,
): void {
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: stmts }, (n) => {
    if (n.of !== "expr") return;
    const e = n.node;
    if (e.kind !== "call") return;

    // `value.call(recv, ...args)` or `value.apply(recv, args)`
    if (
      e.callee.kind === "member" &&
      e.callee.object.kind === "ident" &&
      e.callee.object.name === valueName &&
      (e.callee.name === "call" || e.callee.name === "apply")
    ) {
      const recv: Expr | undefined =
        e.args.length >= 1 ? cloneExpr(e.args[0]!) : undefined;
      let args: Expr[] = [];
      if (e.callee.name === "call") {
        args = expandWrappedArgs(ids, e.args.slice(1), restParamName, methodParamNames, at);
      } else if (e.args.length >= 2) {
        const arg1: Ref<Expr> = e.args[1]!;
        if (
          restParamName !== undefined &&
          arg1.kind === "ident" &&
          arg1.name === restParamName
        ) {
          for (const pName of methodParamNames) {
            args.push({
              id: nextId(ids),
              kind: "ident",
              name: pName,
              start: at.start,
              end: at.end,
            });
          }
        } else if (arg1.kind === "array") {
          for (const elem of arg1.elements) {
            if (elem !== undefined) args.push(cloneExpr(elem));
          }
        }
      }
      rewrites.replace(e, {
        id: nextId(ids),
        kind: "call",
        callee: {
          id: nextId(ids),
          kind: "member",
          object: makeCallRecv(ids, isStatic, className, recv, at),
          name: helperName,
          optional: false,
          start: at.start,
          end: at.end,
        },
        typeArgs: [],
        args,
        optional: false,
        start: e.start,
        end: e.end,
      });
      return;
    }

    // `value(...args)`
    if (e.callee.kind === "ident" && e.callee.name === valueName) {
      const args = expandWrappedArgs(ids, e.args, restParamName, methodParamNames, at);
      rewrites.replace(e, {
        id: nextId(ids),
        kind: "call",
        callee: {
          id: nextId(ids),
          kind: "member",
          object: makeCallRecv(ids, isStatic, className, undefined, at),
          name: helperName,
          optional: false,
          start: at.start,
          end: at.end,
        },
        typeArgs: [],
        args,
        optional: false,
        start: e.start,
        end: e.end,
      });
    }
  });
  if (!rewrites.isEmpty()) rebuiltStmts(stmts, rewrites);
}

function visitRenameIdents(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  n: AnyNode,
  renames: Ref<Map<string, string>>,
  shadowed: Ref<Set<string>>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      if (!shadowed.has(e.name)) {
        const to = renames.get(e.name);
        if (to !== undefined) {
          rewrites.replace(e, {
            id: nextId(ids),
            kind: "ident",
            name: to,
            start: e.start,
            end: e.end,
          });
        }
      }
      return;
    }
    if (e.kind === "arrow" || e.kind === "function") {
      let next = new Set<string>();
      for (const s of shadowed) next.add(s);
      for (const p of e.params) addPatternNames(p.pattern, next);
      forEachChild(n, (c) => visitRenameIdents(ids, rewrites, c, renames, next));
      return;
    }
  }
  forEachChild(n, (c) => visitRenameIdents(ids, rewrites, c, renames, shadowed));
}

// Renames free identifier occurrences in `stmts` according to `renames`.
function renameIdentsInStmts(
  ids: Mut<Ids>,
  stmts: Mut<Stmt[]>,
  renames: Ref<Map<string, string>>,
): void {
  let rewrites = new Rewrites();
  visitRenameIdents(ids, rewrites, { of: "stmts", node: stmts }, renames, new Set<string>());
  if (!rewrites.isEmpty()) rebuiltStmts(stmts, rewrites);
}

function addPatternNames(p: Ref<Pattern | undefined>, out: Mut<Set<string>>): void {
  if (p === undefined) return;
  if (p.kind === "ident") out.add(p.name);
  else if (p.kind === "default") addPatternNames(p.target, out);
  else if (p.kind === "object") {
    for (const prop of p.props) addPatternNames(prop.value, out);
    addPatternNames(p.rest, out);
  } else if (p.kind === "array") {
    for (const elem of p.elements) addPatternNames(elem, out);
    addPatternNames(p.rest, out);
  }
}

function withMemberBodyAndDecorators(
  m: Ref<ClassMember>,
  body: Stmt[],
  decorators: Expr[],
): ClassMember {
  if (m.kind === "method") return { ...m, body, decorators };
  if (m.kind === "get") return { ...m, body, decorators };
  if (m.kind === "set") return { ...m, body, decorators };
  return cloneClassMember(m);
}

function renumberClassMember(m: ClassMember, next: () => usize): ClassMember {
  const start = m.start;
  const end = m.end;
  let dummy: Stmt = {
    id: next(),
    kind: "class",
    name: "__tmp",
    abstract: false,
    decorators: [],
    typeParams: [],
    extends: undefined,
    implements: [],
    members: [m],
    start,
    end,
  };
  let renumbered = renumberStmt(dummy, next);
  if (renumbered.kind === "class") {
    const out = renumbered.members.pop();
    if (out !== undefined) return out;
  }
  panic("internal error: renumberClassMember lost member");
}

// Applies a TC39 field decorator: `(undefined, context) => (initialValue) => newInitialValue`.
/** @throws {CompileError} */
function applyFieldDecorator(
  compilation: Mut<Compilation>,
  cls: Ref<ClassNode & { kind: "class" }>,
  memberIndex: usize,
  prep: Ref<Tc39Prepared>,
  at: Ref<Span>,
): Stmt[] {
  const m: Ref<ClassMember> = cls.members[memberIndex]!;
  if (m.kind !== "field")
    throw catalogued(
      "E1104",
      "decorators.memberTarget",
      [prep.callable.name, m.kind],
      at.start,
      at.end,
    );

  const fName = propertyNameText(m.name);
  const isStatic = m.modifiers.includes("static");
  const isPrivate =
    m.modifiers.includes("private") || fName.startsWith("#");
  const ctx: Tc39Context = {
    kind: "field",
    name: fName,
    isStatic,
    isPrivate,
  };

  const unwrapped = unwrapDecorator(compilation.ids, prep, ctx, at);
  const ret = unwrapped.returned;

  // No initializer transform returned: strip decorator and leave field unchanged.
  if (ret === undefined) {
    let members: ClassMember[] = [];
    for (let i: usize = 0; i < cls.members.length; i++) {
      if (i !== memberIndex) {
        members.push(cloneClassMember(cls.members[i]!));
        continue;
      }
      members.push({ ...m, decorators: m.decorators.slice(0, -1) });
    }
    return [
      {
        ...cls,
        id: nextId(compilation.ids),
        members,
      },
    ];
  }

  const initFn = callableFromExpr(ret, prep.callable.name);
  if (initFn === undefined) {
    throw catalogued(
      "E1104",
      "decorators.fieldReturn",
      [prep.callable.name],
      at.start,
      at.end,
    );
  }

  // Build a private static helper method `__dec_init_<field>_<N>(initialValue: T): T { ... }`
  // and rewrite the field initializer to `ClassName.__dec_init_<field>_<N>(oldInit)`.
  const helperName = `__dec_init_${safeIdent(fName)}_${compilation.counts.expansions++}`;
  let helperParams: Param[] = [];
  if (initFn.params.length >= 1) {
    const p0: Ref<Param> = initFn.params[0]!;
    helperParams.push({
      ...cloneParam(p0),
      type:
        p0.type !== undefined
          ? cloneTypeNode(p0.type)
          : m.type !== undefined
            ? cloneTypeNode(m.type)
            : undefined,
      decorators: [],
    });
  }

  let bodyStmts: Stmt[];
  if (Array.isArray(initFn.body)) {
    bodyStmts = cloneStmts(initFn.body);
  } else {
    bodyStmts = [
      {
        id: nextId(compilation.ids),
        kind: "return",
        value: cloneExpr(initFn.body),
        start: at.start,
        end: at.end,
      },
    ];
  }
  let combined = renumberStmts([...unwrapped.prelude, ...bodyStmts], () =>
    nextId(compilation.ids),
  );

  const hasHelperParam = helperParams.length > 0;
  const helper: ClassMember = renumberClassMember(
    {
      id: nextId(compilation.ids),
      kind: "method",
      modifiers: ["private", "static"],
      decorators: [],
      name: helperName,
      optional: false,
      generator: false,
      typeParams: [],
      params: helperParams,
      returnType: m.type !== undefined ? cloneTypeNode(m.type) : undefined,
      body: combined,
      start: m.start,
      end: m.end,
    },
    () => nextId(compilation.ids),
  );
  markGenerated(
    compilation.generated,
    { of: "classMember", node: helper },
    {
      site: { macro: `@${prep.callable.name}`, start: at.start, end: at.end },
      own: { start: cls.start, end: cls.end },
    },
  );

  const className = cls.name ?? "";
  let callArgs: Expr[] = [];
  if (hasHelperParam) {
    callArgs.push(
      m.init !== undefined
        ? cloneExpr(m.init)
        : {
            id: nextId(compilation.ids),
            kind: "ident",
            name: "undefined",
            start: at.start,
            end: at.end,
          },
    );
  }
  const newInit: Expr = renumberExpr(
    {
      id: nextId(compilation.ids),
      kind: "call",
      callee: {
        id: nextId(compilation.ids),
        kind: "member",
        object: {
          id: nextId(compilation.ids),
          kind: "ident",
          name: className,
          start: at.start,
          end: at.end,
        },
        name: helperName,
        optional: false,
        start: at.start,
        end: at.end,
      },
      typeArgs: [],
      args: callArgs,
      optional: false,
      start: m.start,
      end: m.end,
    },
    () => nextId(compilation.ids),
  );

  let members: ClassMember[] = [];
  for (let i: usize = 0; i < cls.members.length; i++) {
    if (i !== memberIndex) {
      members.push(cloneClassMember(cls.members[i]!));
      continue;
    }
    members.push({
      ...m,
      decorators: m.decorators.slice(0, -1),
      init: cloneExpr(newInit),
    });
  }
  members.push(helper);

  return [
    {
      ...cls,
      id: nextId(compilation.ids),
      members,
    },
  ];
}

// Applies a TC39 class decorator: `(value, context) => void | value | class extends value { ... }`.
/** @throws {CompileError} */
function applyClassDecorator(
  compilation: Mut<Compilation>,
  cls: Ref<ClassNode & { kind: "class" }>,
  prep: Ref<Tc39Prepared>,
  at: Ref<Span>,
): Stmt[] {
  const className = cls.name ?? "";
  const ctx: Tc39Context = {
    kind: "class",
    name: className,
    isStatic: false,
    isPrivate: false,
  };

  const unwrapped = unwrapDecorator(compilation.ids, prep, ctx, at);
  const ret = unwrapped.returned;

  // Case 1: returns nothing / `undefined` / `value` -> keep class, run any prelude in a static block.
  if (
    ret === undefined ||
    (ret.kind === "ident" &&
      unwrapped.valueName !== undefined &&
      ret.name === unwrapped.valueName)
  ) {
    let members = cls.members.map((m) => cloneClassMember(m));
    if (unwrapped.prelude.length > 0) {
      const sb: ClassMember = renumberClassMember(
        {
          id: nextId(compilation.ids),
          kind: "staticBlock",
          modifiers: [],
          decorators: [],
          body: unwrapped.prelude,
          start: at.start,
          end: at.end,
        },
        () => nextId(compilation.ids),
      );
      markGenerated(
        compilation.generated,
        { of: "classMember", node: sb },
        {
          site: { macro: `@${prep.callable.name}`, start: at.start, end: at.end },
          own: { start: cls.start, end: cls.end },
        },
      );
      members.push(sb);
    }
    return [
      {
        ...cls,
        id: nextId(compilation.ids),
        decorators: cls.decorators.slice(0, -1),
        members,
      },
    ];
  }

  // Case 2: returns `class extends value { ... }` -> rename original to a hidden base class
  // and emit the wrapper class under the original name extending it.
  if (ret.kind === "class") {
    const extendsValue =
      ret.extends !== undefined &&
      ret.extends.kind === "ident" &&
      unwrapped.valueName !== undefined &&
      ret.extends.name === unwrapped.valueName;
    if (!extendsValue && ret.extends !== undefined) {
      throw catalogued(
        "E1104",
        "decorators.classReturn",
        [prep.callable.name],
        at.start,
        at.end,
      );
    }

    // Separate simple `const x = expr;` bindings from side-effect statements in `prelude`.
    let constBindings = new Map<string, Expr>();
    let sideEffects: Stmt[] = [];
    for (const s of unwrapped.prelude) {
      if (s.kind === "let" && s.keyword === "const" && s.declarations.length === 1) {
        const d0: Ref<Declarator> = s.declarations[0]!;
        if (d0.target.kind === "ident" && d0.init !== undefined) {
          constBindings.set(d0.target.name, cloneExpr(d0.init!));
          continue;
        }
      }
      sideEffects.push(cloneStmt(s));
    }

    let wrapperMembers: ClassMember[] = [];
    for (const wm of ret.members) {
      let copy = cloneClassMember(wm);
      if (constBindings.size > 0)
        copy = substituteExprBindingsInMember(
          compilation.ids,
          copy,
          constBindings,
        );
      wrapperMembers.push(
        renumberClassMember(copy, () => nextId(compilation.ids)),
      );
    }
    if (sideEffects.length > 0) {
      wrapperMembers.push(
        renumberClassMember(
          {
            id: nextId(compilation.ids),
            kind: "staticBlock",
            modifiers: [],
            decorators: [],
            body: sideEffects,
            start: at.start,
            end: at.end,
          },
          () => nextId(compilation.ids),
        ),
      );
    }

    if (!extendsValue) {
      const replaced: Stmt = {
        id: nextId(compilation.ids),
        kind: "class",
        name: cls.name,
        abstract: ret.abstract,
        decorators: cls.decorators.slice(0, -1),
        typeParams: cls.typeParams.map((tp) => ({ ...tp })),
        extends: undefined,
        implements: cls.implements.map((t) => cloneTypeNode(t)),
        members: wrapperMembers,
        derives: cls.derives !== undefined ? [...cls.derives] : undefined,
        start: cls.start,
        end: cls.end,
      };
      return [replaced];
    }

    const baseName = `__dec_${safeIdent(className)}_${compilation.counts.expansions++}`;
    const baseClass: Stmt = {
      ...cls,
      id: nextId(compilation.ids),
      name: baseName,
      decorators: [],
      members: cls.members.map((m) => cloneClassMember(m)),
    };
    const subClass: Stmt = {
      id: nextId(compilation.ids),
      kind: "class",
      name: cls.name,
      abstract: ret.abstract,
      decorators: cls.decorators.slice(0, -1),
      typeParams: cls.typeParams.map((tp) => ({ ...tp })),
      extends: {
        id: nextId(compilation.ids),
        kind: "ident",
        name: baseName,
        start: at.start,
        end: at.end,
      },
      implements: cls.implements.map((t) => cloneTypeNode(t)),
      members: wrapperMembers,
      derives: cls.derives !== undefined ? [...cls.derives] : undefined,
      start: cls.start,
      end: cls.end,
    };
    return [baseClass, subClass];
  }

  throw catalogued(
    "E1104",
    "decorators.classReturn",
    [prep.callable.name],
    at.start,
    at.end,
  );
}

function visitSubBindings(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  n: AnyNode,
  bindings: Ref<Map<string, Expr>>,
  shadowed: Ref<Set<string>>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      if (!shadowed.has(e.name)) {
        const val = bindings.get(e.name);
        if (val !== undefined) {
          rewrites.replace(
            e,
            renumberExpr(cloneExpr(val), () => nextId(ids)),
          );
        }
      }
      return;
    }
    if (e.kind === "arrow" || e.kind === "function") {
      let next = new Set<string>();
      for (const s of shadowed) next.add(s);
      for (const p of e.params) addPatternNames(p.pattern, next);
      forEachChild(n, (c) => visitSubBindings(ids, rewrites, c, bindings, next));
      return;
    }
  }
  forEachChild(n, (c) => visitSubBindings(ids, rewrites, c, bindings, shadowed));
}

// Substitutes `const` bindings (e.g. factory arguments) into a wrapper class's member.
function substituteExprBindingsInMember(
  ids: Mut<Ids>,
  m: ClassMember,
  bindings: Ref<Map<string, Expr>>,
): ClassMember {
  let rewrites = new Rewrites();
  let initShadow = new Set<string>();
  if (
    m.kind === "method" ||
    m.kind === "constructor" ||
    m.kind === "get" ||
    m.kind === "set"
  ) {
    for (const p of m.params) addPatternNames(p.pattern, initShadow);
  }
  visitSubBindings(ids, rewrites, { of: "classMember", node: m }, bindings, initShadow);
  return rewrites.isEmpty() ? m : rebuiltClassMember(m, rewrites);
}

// After all expansion rounds finish, records local decorator names in `foldedUsed` (so imports
// of TC39 decorators don't trigger unused-import warnings) and elides top-level TC39 decorator
// declarations that are never referenced at runtime.
export function finalizeTc39Decorators(
  ids: Mut<Ids>,
  loaded: Mut<Loaded>,
  defStarts: Ref<Set<usize>>,
  usedNames: Ref<Map<usize, Set<string>>>,
): void {
  for (const [modIdx, names] of usedNames) {
    if (modIdx >= loaded.modules.length) continue;
    const m: Mut<Module> = loaded.modules[modIdx]!;
    let set = new Set<string>();
    if (m.foldedUsed !== undefined)
      for (const existing of m.foldedUsed!) set.add(existing);
    for (const n of names) set.add(n);
    m.foldedUsed = set;
  }
  if (defStarts.size === 0) return;

  // Collect all identifier names referenced in every module outside the decorator definitions themselves.
  let referenced = new Set<string>();
  for (const m of loaded.modules) {
    for (const s of m.statements) {
      const d = declOfStmt(s);
      if (defStarts.has(s.start) || defStarts.has(d.start)) continue;
      if (s.kind === "import" || s.kind === "exportNamed") continue;
      walk({ of: "stmt", node: s }, (n) => {
        if (n.of === "expr" && n.node.kind === "ident")
          referenced.add(n.node.name);
      });
    }
  }

  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Mut<Module> = loaded.modules[i]!;
    let next: Stmt[] = [];
    let changed = false;
    for (const s of m.statements) {
      const d = declOfStmt(s);
      if (!defStarts.has(s.start) && !defStarts.has(d.start)) {
        next.push(cloneStmt(s));
        continue;
      }
      let name: string | undefined = undefined;
      if (d.kind === "function") name = d.name;
      else if (d.kind === "let" && d.declarations.length === 1) {
        const d0: Ref<Declarator> = d.declarations[0]!;
        if (d0.target.kind === "ident") name = d0.target.name;
      }
      if (name === undefined || referenced.has(name)) {
        next.push(cloneStmt(s));
        continue;
      }
      changed = true;
      // Keep an empty exported stub so cross-module `import { dec }` still resolves cleanly.
      if (s.kind === "export" && name !== undefined) {
        const stub: Func = {
          id: nextId(ids),
          kind: "function",
          name,
          async: false,
          generator: false,
          macro: false,
          typeParams: [],
          params: [],
          returnType: {
            id: nextId(ids),
            kind: "ref",
            name: "void",
            args: [],
            start: s.start,
            end: s.end,
          },
          body: [],
          start: s.start,
          end: s.end,
        };
        next.push({
          id: nextId(ids),
          kind: "export",
          body: stub,
          start: s.start,
          end: s.end,
        });
      }
    }
    if (changed) m.statements = next;
  }
}
