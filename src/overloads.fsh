import assert from "std:assert";
import { catalogued, CompileError } from "./diag.fsh";
import {
  dup,
  nextId,
  renumberParam,
  renumberTypeNode,
  Rewrites,
  walkWhile,
  type Ids,
} from "./nodes.fsh";
import type {
  ClassMember,
  ClassNode,
  Declarator,
  Expr,
  Func,
  Param,
  Pattern,
  Span,
  Stmt,
  TypeMember,
  TypeNode,
} from "./parser.fsh";
import {
  cloneClassMember,
  cloneClassNode,
  cloneFunc,
  cloneParam,
  cloneTypeMember,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import { unsupported } from "./unsupported.fsh";

// Overload signatures are the bodyless declarations of a name right before its implementation.
// Each becomes a function of its own, named apart, whose body calls the implementation and gives
// what it returns as the signature's return type, narrowed at run time where the implementation's
// is wider. The implementation lists them in order, as a call tries them, and only a signature's
// own body calls it directly.

// The implementation's call in a signature's body, which no overload is chosen for.
export type Direct = { implementation?: true };

type Method = Extract<ClassMember, { kind: "method" }>;

function sigName(s: Ref<Stmt>): string | undefined {
  if (s.kind === "function" && s.body === undefined && s.js === undefined)
    return s.name;
  if (
    s.kind === "export" &&
    s.body.kind === "function" &&
    s.body.body === undefined &&
    s.body.js === undefined
  )
    return s.body.name;
  return undefined;
}

function isImplFor(s: Ref<Stmt>, name: string): boolean {
  if (s.kind === "function")
    return s.body !== undefined && s.js === undefined && s.name === name;
  if (s.kind === "export" && s.body.kind === "function")
    return (
      s.body.body !== undefined &&
      s.body.js === undefined &&
      s.body.name === name
    );
  return false;
}

function takeFunc(s: Stmt): Func {
  if (s.kind === "function") return s;
  assert(
    s.kind === "export" && s.body.kind === "function",
    "internal error: takeFunc on a statement that is no function",
  );
  return s.body;
}

function replaceStmtFunc(
  rewrites: Mut<Rewrites>,
  s: Ref<Stmt>,
  overloadNames: string[],
): void {
  if (s.kind === "function") {
    let implClone = cloneFunc(s);
    implClone.overloadNames = overloadNames;
    rewrites.replaceFunc(s, implClone);
  } else if (s.kind === "export" && s.body.kind === "function") {
    let implClone = cloneFunc(s.body);
    implClone.overloadNames = overloadNames;
    rewrites.replaceFunc(s.body, implClone);
  }
}

function implThrowsClone(ids: Mut<Ids>, s: Ref<Stmt>): TypeNode | undefined {
  if (s.kind === "function" && s.throws !== undefined)
    return renumberTypeNode(cloneTypeNode(s.throws), () => nextId(ids));
  if (
    s.kind === "export" &&
    s.body.kind === "function" &&
    s.body.throws !== undefined
  )
    return renumberTypeNode(cloneTypeNode(s.body.throws), () => nextId(ids));
  return undefined;
}

/** @throws {CompileError} */
export function lowerOverloads(ids: Mut<Ids>, program: Stmt[]): Stmt[] {
  // Reversed, so each statement is taken from the end in order.
  let rem = program;
  rem.reverse();
  let out: Stmt[] = [];
  let rewrites = new Rewrites();
  while (rem.length > 0) {
    const top = rem.length - 1;
    const fname = sigName(rem[top]!);
    let k: usize = 0;
    if (fname !== undefined) {
      while (k < rem.length && sigName(rem[top - k]!) === fname) k++;
    }
    if (
      k === 0 ||
      k >= rem.length ||
      fname === undefined ||
      !isImplFor(rem[top - k]!, fname)
    ) {
      out.push(rem.pop()!);
      continue;
    }
    let run: Func[] = [];
    for (let m: usize = 0; m < k; m++) run.push(takeFunc(rem.pop()!));
    const implStmt = rem.pop()!;
    let wrappers: Func[] = [];
    let overloadNames: string[] = [];
    for (let n: usize = 0; run.length > 0; n++) {
      const sig = signatureFunction(ids, run.shift()!, fname, n, implStmt);
      overloadNames.push(sig.name);
      wrappers.push(sig);
    }
    replaceStmtFunc(rewrites, implStmt, overloadNames);
    out.push(implStmt);
    for (let w = wrappers; w.length > 0;) out.push(w.shift()!);
  }
  holdsClasses(ids, rewrites, out);
  holdsNested(ids, rewrites, out);
  holdsInterfaces(rewrites, out);
  rebuiltStmts(out, rewrites);
  return out;
}

// A signature as a function of its own, the `n`th of `fname`'s, calling the implementation.
/** @throws {CompileError} */
function signatureFunction(
  ids: Mut<Ids>,
  sig: Func,
  fname: string,
  n: usize,
  implementation: Ref<Stmt>,
): Func {
  let out = sig;
  const params = signatureParams(ids, out.params);
  let args: Expr[] = [];
  for (const p of params) args.push(argument(ids, p));
  const call: Expr = {
    id: nextId(ids),
    kind: "call",
    callee: {
      id: nextId(ids),
      kind: "ident",
      name: fname,
      start: out.start,
      end: out.end,
    },
    typeArgs: [],
    args,
    optional: false,
    implementation: true,
    start: out.start,
    end: out.end,
  };
  const throws =
    out.throws !== undefined
      ? out.throws
      : implThrowsClone(ids, implementation);
  const shape = implShape(implementation);
  const [retType, body] = wrapped(
    ids,
    out.start,
    out.end,
    out.returnType,
    call,
    shape,
  );
  out.id = nextId(ids);
  out.async = shape === "async";
  out.generator = false;
  out.name = `${fname} overload ${n + 1}`;
  out.params = params;
  out.returnType = retType;
  out.body = body;
  out.signature = true;
  out.throws = throws;
  return out;
}

// Overloads in the statement lists inside the program, a function's, a block's or a namespace's,
// lowered in place: the signatures and implementation are replaced in turn by the implementation
// and then each signature's function, so each list keeps its length.
/** @throws {CompileError} */
function holdsNested(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  program: Ref<Stmt[]>,
) {
  let failed: CompileError | undefined = undefined;
  walkWhile({ of: "stmts", node: program }, (item) => {
    try {
      // The walk passes through statement lists without giving them, so each is reached from
      // the node holding it.
      if (item.of === "stmt") {
        const st = item.node;
        if (st.kind === "function" && st.body !== undefined)
          lowerRuns(ids, rewrites, st.body!);
        else if (st.kind === "block") lowerRuns(ids, rewrites, st.body);
        else if (st.kind === "namespace" && st.body !== undefined)
          lowerRuns(ids, rewrites, st.body!);
      } else if (item.of === "expr") {
        const ex = item.node;
        if (ex.kind === "function") lowerRuns(ids, rewrites, ex.body);
        else if (ex.kind === "arrow" && Array.isArray(ex.body))
          lowerRuns(ids, rewrites, ex.body);
      }
      return true;
    } catch (e) {
      if (e instanceof CompileError) failed = e;
      return false;
    }
  });
  if (failed !== undefined) throw failed!;
}

/** @throws {CompileError} */
function lowerRuns(ids: Mut<Ids>, rewrites: Mut<Rewrites>, list: Ref<Stmt[]>) {
  let k: usize = 0;
  while (k < list.length) {
    const fname = sigName(list[k]!);
    if (fname === undefined) {
      k++;
      continue;
    }
    let j = k;
    while (j < list.length && sigName(list[j]!) === fname) j++;
    if (j >= list.length || !isImplFor(list[j]!, fname)) {
      k = j;
      continue;
    }
    const implStmt: Ref<Stmt> = list[j]!;
    let impl = funcCopy(implStmt);
    let wrappers: Func[] = [];
    let overloadNames: string[] = [];
    for (let n: usize = 0; k + n < j; n++) {
      const sig = signatureFunction(
        ids,
        funcCopy(list[k + n]!),
        fname,
        n,
        implStmt,
      );
      overloadNames.push(sig.name);
      wrappers.push(sig);
    }
    impl.overloadNames = overloadNames;
    replaceIn(rewrites, list[k]!, impl);
    for (let n: usize = 0; wrappers.length > 0; n++)
      replaceIn(rewrites, list[k + n + 1]!, wrappers.shift()!);
    k = j + 1;
  }
}

function funcCopy(s: Ref<Stmt>): Func {
  if (s.kind === "export" && s.body.kind === "function")
    return cloneFunc(s.body);
  assert(
    s.kind === "function",
    "internal error: funcCopy on a statement that is no function",
  );
  return cloneFunc(s);
}

function replaceIn(rewrites: Mut<Rewrites>, s: Ref<Stmt>, by: Func): void {
  if (s.kind === "export" && s.body.kind === "function")
    rewrites.replaceFunc(s.body, by);
  else if (s.kind === "function") rewrites.replaceFunc(s, by);
}

// Every class, declared or written as an expression, has its method overloads lowered.
/** @throws {CompileError} */
function holdsClasses(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  program: Ref<Stmt[]>,
) {
  let failed: CompileError | undefined = undefined;
  walkWhile({ of: "stmts", node: program }, (item) => {
    try {
      if (item.of === "stmt" && item.node.kind === "class") {
        const c = item.node;
        if (hasMethodOverloads(c.members)) {
          const members = lowerMembers(ids, rewrites, c);
          let cloned = cloneClassNode(c);
          cloned.members = members;
          rewrites.replaceStmt(c, { kind: "class" as const, ...cloned });
        }
      } else if (item.of === "expr" && item.node.kind === "class") {
        const c = item.node;
        if (hasMethodOverloads(c.members)) {
          const members = lowerMembers(ids, rewrites, c);
          let cloned = cloneClassNode(c);
          cloned.members = members;
          rewrites.replace(c, { kind: "class" as const, ...cloned });
        }
      }
      return true;
    } catch (e) {
      if (e instanceof CompileError) failed = e;
      return false;
    }
  });
  if (failed !== undefined) throw failed!;
}

function asMethod(m: Ref<ClassMember>): Method | undefined {
  const c = cloneClassMember(m);
  return c.kind === "method" ? c : undefined;
}

function isBodylessMethod(
  m: Ref<ClassMember> | undefined,
  name: Ref<string | Expr>,
): boolean {
  if (m === undefined || m.kind !== "method" || m.body !== undefined)
    return false;
  return (
    typeof m.name === "string" && typeof name === "string" && m.name === name
  );
}

function hasMethodOverloads(members: Ref<ClassMember[]>): boolean {
  for (let i: usize = 0; i < members.length; i++) {
    const m: Ref<ClassMember> = members[i]!;
    let j = i;
    if (m.kind === "method") {
      while (j < members.length && isBodylessMethod(members[j]!, m.name)) j++;
    }
    if (j > i && j < members.length) {
      const impl: Ref<ClassMember> = members[j]!;
      if (
        impl.kind === "method" &&
        typeof impl.name === "string" &&
        m.kind === "method" &&
        typeof m.name === "string" &&
        impl.name === m.name &&
        impl.body !== undefined
      ) {
        return true;
      }
    }
  }
  return false;
}

/** @throws {CompileError} */
function lowerMembers(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  c: Ref<ClassNode>,
): ClassMember[] {
  let out: ClassMember[] = [];
  const members: Ref<ClassMember[]> = c.members;
  for (let i: usize = 0; i < members.length; i++) {
    const m: Ref<ClassMember> = members[i]!;
    let j = i;
    if (m.kind === "method") {
      while (j < members.length && isBodylessMethod(members[j]!, m.name)) j++;
    }
    if (j === i || j >= members.length) {
      out.push(cloneClassMember(m));
      continue;
    }
    const impl: Ref<ClassMember> = members[j]!;
    if (
      impl.kind !== "method" ||
      typeof impl.name !== "string" ||
      m.kind !== "method" ||
      typeof m.name !== "string" ||
      impl.name !== m.name ||
      impl.body === undefined
    ) {
      out.push(cloneClassMember(m));
      continue;
    }
    const implName = impl.name;
    const isStatic = impl.modifiers.includes("static");
    let run: Method[] = [];
    for (let k = i; k < j; k++) run.push(asMethod(members[k]!)!);
    const mixed = run.find((s) => s.modifiers.includes("static") !== isStatic);
    if (mixed !== undefined)
      throw catalogued(
        "E0410",
        "overloads.staticMismatch",
        [implName],
        mixed.start,
        mixed.end,
      );
    const shape = shapeOf(impl.modifiers.includes("async"), impl.generator);
    if (isStatic && c.name === undefined)
      throw unsupported(
        "unsupported.staticMethodOverloadsInUnnamedClasses",
        span(impl),
      );
    const receiver = (params: Ref<Param[]>): Param | undefined => {
      if (params.length === 0) return undefined;
      const first: Ref<Param> = params[0]!;
      return first.pattern.kind === "ident" && first.pattern.name === "this"
        ? cloneParam(first)
        : undefined;
    };
    const own = receiver(impl.params);
    let wrappers: Method[] = [];
    let overloadNames: string[] = [];
    for (let n: usize = 0; run.length > 0; n++) {
      let sig = run.shift()!;
      const mine = receiver(sig.params);
      if (mine !== undefined) sig.params.shift();
      const params = signatureParams(ids, sig.params);
      let args: Expr[] = [];
      for (const p of params) args.push(argument(ids, p));
      const object: Expr = isStatic
        ? {
            id: nextId(ids),
            kind: "ident",
            name: c.name!,
            start: sig.start,
            end: sig.end,
          }
        : { id: nextId(ids), kind: "this", start: sig.start, end: sig.end };
      const call: Expr = {
        id: nextId(ids),
        kind: "call",
        callee: {
          id: nextId(ids),
          kind: "member",
          object,
          name: implName,
          optional: false,
          start: sig.start,
          end: sig.end,
        },
        typeArgs: [],
        args,
        optional: false,
        implementation: true,
        start: sig.start,
        end: sig.end,
      };
      const self =
        mine !== undefined
          ? mine
          : own !== undefined
            ? renumberParam(cloneParam(own), () => nextId(ids))
            : undefined;
      const throws =
        sig.throws !== undefined
          ? sig.throws
          : impl.throws !== undefined
            ? renumberTypeNode(cloneTypeNode(impl.throws), () => nextId(ids))
            : undefined;
      const [retType, body] = wrapped(
        ids,
        sig.start,
        sig.end,
        sig.returnType,
        call,
        shape,
      );
      const overloadName = `${implName} overload ${n + 1}`;
      overloadNames.push(overloadName);
      sig.id = nextId(ids);
      sig.name = overloadName;
      sig.params = self !== undefined ? [self, ...params] : params;
      sig.returnType = retType;
      sig.body = body;
      sig.signature = true;
      sig.throws = throws;
      sig.generator = false;
      sig.modifiers = sig.modifiers.filter((m) => m !== "async");
      if (shape === "async") sig.modifiers.push("async");
      wrappers.push(sig);
    }
    for (let w = wrappers; w.length > 0;) out.push(w.shift()!);
    let implClone = asMethod(impl)!;
    implClone.overloadNames = overloadNames;
    out.push(rewrites.replaceClassMember(impl, implClone));
    i = j;
  }
  return out;
}

// An interface's method declared with several signatures has each named apart as a class's
// overloads are, `<name> overload <n>` in the order declared, so a class satisfies them with its
// matching overloads by name and a call takes the first its arguments pass for.
function holdsInterfaces(rewrites: Mut<Rewrites>, program: Ref<Stmt[]>) {
  walkWhile({ of: "stmts", node: program }, (item) => {
    if (
      item.of === "stmt" &&
      item.node.kind === "interface" &&
      item.node.js === undefined
    )
      nameSignatures(rewrites, item.node.members);
    return true;
  });
}

function nameSignatures(rewrites: Mut<Rewrites>, members: Ref<TypeMember[]>) {
  let counts = new Map<string, usize>();
  for (const m of members) {
    if (m.kind === "method" && m.static !== true && typeof m.name === "string")
      counts.set(m.name, (counts.get(m.name) ?? 0) + 1);
  }
  let seen = new Map<string, usize>();
  for (const m of members) {
    if (m.kind !== "method" || m.static === true || typeof m.name !== "string")
      continue;
    const name = m.name;
    if (counts.get(name)! < 2) continue;
    const n = (seen.get(name) ?? 0) + 1;
    seen.set(name, n);
    let named = cloneTypeMember(m);
    if (named.kind === "method") named.name = `${name} overload ${n}`;
    rewrites.replaceTypeMember(m, named);
  }
}

// A signature's parameters as its function's: a destructured one named, since it is only passed on.
/** @throws {CompileError} */
function signatureParams(ids: Mut<Ids>, sigParams: Param[]): Param[] {
  let out: Param[] = [];
  for (let i: usize = 0; sigParams.length > 0; i++) {
    let param = sigParams.shift()!;
    if (param.default !== undefined)
      throw catalogued(
        "E0410",
        "overloads.noDefault",
        [],
        param.default.start,
        param.default.end,
      );
    if (param.pattern.kind !== "ident") {
      param.id = nextId(ids);
      param.pattern = {
        id: nextId(ids),
        kind: "ident",
        name: `argument ${i}`,
        start: param.pattern.start,
        end: param.pattern.end,
      };
    }
    out.push(param);
  }
  return out;
}

function argument(ids: Mut<Ids>, p: Ref<Param>): Expr {
  const pname = p.pattern.kind === "ident" ? p.pattern.name : "";
  const name: Expr = {
    id: nextId(ids),
    kind: "ident",
    name: pname,
    start: p.start,
    end: p.end,
  };
  return p.rest
    ? {
        id: nextId(ids),
        kind: "spread",
        value: name,
        start: p.start,
        end: p.end,
      }
    : name;
}

// What a signature's function is, from its implementation: an async implementation's is async
// and awaits it, a generator's hands on the generator it makes, and any other calls it plainly.
type Shape = "plain" | "async" | "generator";

function shapeOf(async: boolean, generator: boolean): Shape {
  return generator ? "generator" : async ? "async" : "plain";
}

function implShape(s: Ref<Stmt>): Shape {
  if (s.kind === "function") return shapeOf(s.async, s.generator);
  if (s.kind === "export" && s.body.kind === "function")
    return shapeOf(s.body.async, s.body.generator);
  return "plain";
}

function isVoid(t: Ref<TypeNode>): boolean {
  return t.kind === "ref" && t.name === "void" && t.args.length === 0;
}

// The signature's body: the implementation's call, its value given as the signature's type. An
// async one's value is the awaited call's, narrowed to its `Promise<T>`'s T. A generator's is the
// implementation's generator itself, which the signature's type has to fit as written, since
// what it yields is only known as it runs.
/** @throws {CompileError} */
function wrapped(
  ids: Mut<Ids>,
  start: usize,
  end: usize,
  returnType: TypeNode | undefined,
  call: Expr,
  shape: Shape,
): [TypeNode | undefined, Stmt[]] {
  if (returnType === undefined)
    throw catalogued("E0410", "overloads.needsReturnType", [], start, end);
  if (shape === "generator")
    return [
      returnType,
      [{ id: nextId(ids), kind: "return", value: call, start, end }],
    ];
  if (shape === "async") {
    if (
      returnType.kind !== "ref" ||
      returnType.name !== "Promise" ||
      returnType.args.length !== 1
    )
      throw catalogued(
        "E0305",
        "check.asyncReturnType",
        [],
        returnType.start,
        returnType.end,
      );
    const awaited: Expr = {
      id: nextId(ids),
      kind: "unary",
      op: "await",
      operand: call,
      start,
      end,
    };
    if (isVoid(returnType.args[0]!))
      return [
        returnType,
        [{ id: nextId(ids), kind: "expr", expr: awaited, start, end }],
      ];
    const gives = cloneTypeNode(returnType.args[0]!);
    // Named first, since an await is taken only as a statement's whole value.
    const result: Expr = {
      id: nextId(ids),
      kind: "ident",
      name: "overload result",
      start,
      end,
    };
    const target: Pattern = {
      id: nextId(ids),
      kind: "ident",
      name: "overload result",
      start,
      end,
    };
    const declaration: Declarator = {
      id: nextId(ids),
      target,
      type: undefined,
      init: awaited,
      start,
      end,
    };
    const named: Stmt = {
      id: nextId(ids),
      kind: "let",
      keyword: "const",
      declarations: [declaration],
      start,
      end,
    };
    const value: Expr = {
      id: nextId(ids),
      kind: "nonNull",
      expr: result,
      narrows: gives,
      start,
      end,
    };
    return [
      returnType,
      [named, { id: nextId(ids), kind: "return", value, start, end }],
    ];
  }
  if (isVoid(returnType))
    return [
      returnType,
      [{ id: nextId(ids), kind: "expr", expr: call, start, end }],
    ];
  const [ret1, ret2] = dup(returnType);
  const value: Expr = {
    id: nextId(ids),
    kind: "nonNull",
    expr: call,
    narrows: ret2,
    start,
    end,
  };
  return [ret1, [{ id: nextId(ids), kind: "return", value, start, end }]];
}

function span(at: Ref<Span>): Span {
  return { start: at.start, end: at.end };
}
