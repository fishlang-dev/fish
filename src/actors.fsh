import type { Compilation } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import {
  nextId,
  renumberParam,
  renumberTypeNode,
  respanStmt,
  Rewrites,
  walk,
} from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type Param,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import {
  cloneClassMember,
  cloneParam,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import { markGenerated } from "./warnings.fsh";

// `@actor class C { ... }`, lowered as its macro round applies it. The class as written becomes
// the actor's state, `C state`, a name no program can write, its methods taking `this` mutably.
// `C` becomes the handle: its fields are the mailbox std's `__actorStart` serves on a task of
// its own, and each public method sends a job to it that takes the state, runs the method, sends
// what it gave back to the caller and hands the state back. One job holds the state at a time,
// so calls run one after another and the state needs no lock. Clones of a handle share the actor.
// A call that panics ends the actor: it, the calls waiting and every later one panic in their callers.

const STATE = "__ActorState";
const RETURN = "__ActorReturn";
const ARG = "__ActorArg";

// A public method the handle forwards: what its callers await, whether it gives a Promise the job
// awaits, and its arguments as the job passes them on.
type Forwarded = {
  name: string;
  params: Param[];
  doc: string | undefined;
  gives: TypeNode | undefined;
  awaited: boolean;
  args: string;
};

function actorError(
  key: string,
  args: string[],
  start: usize,
  end: usize,
): CompileError {
  return catalogued("E1104", key, args, start, end);
}

/** @throws {CompileError | Error} */
export function actorClasses(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  at: Ref<Expr>,
): Stmt[] {
  if (d.kind !== "class" || at.kind === "call")
    throw actorError("macros.actorTarget", [], at.start, at.end);
  const name = d.name;
  if (
    name === undefined ||
    d.typeParams.length > 0 ||
    d.abstract ||
    d.extends !== undefined ||
    d.implements.length > 0
  )
    throw actorError("macros.actorShape", [], d.start, d.end);
  const stateName = `${name} state`;
  const none: Expr[] = [];
  let members: ClassMember[] = [];
  let forwarded: Forwarded[] = [];
  let ctorParams: Param[] = [];
  let ctorArgs = "";
  for (const m of d.members) {
    if (m.modifiers.includes("static"))
      throw actorError("macros.actorMember", [], m.start, m.end);
    if (m.kind === "field") members.push(cloneClassMember(m));
    else if (m.kind === "constructor") {
      if (m.throws !== undefined || m.body === undefined)
        throw actorError("macros.actorMember", [], m.start, m.end);
      ctorArgs = argsOf(m.params);
      ctorParams = handleParams(compilation, m.params);
      members.push(cloneClassMember(m));
    } else if (m.kind === "method") {
      if (
        m.generator ||
        m.typeParams.length > 0 ||
        m.throws !== undefined ||
        m.body === undefined ||
        typeof m.name !== "string"
      )
        throw actorError("macros.actorMember", [], m.start, m.end);
      const internal =
        m.name.startsWith("#") ||
        m.modifiers.includes("private") ||
        m.modifiers.includes("protected");
      if (!internal) forwarded.push(forward(compilation, m, m.name));
      members.push(mutableThis(compilation, m));
    } else throw actorError("macros.actorMember", [], m.start, m.end);
  }
  const state: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    name: stateName,
    decorators: none,
    members,
  };
  const handle = handleClass(
    compilation,
    d,
    at,
    stateName,
    ctorParams,
    ctorArgs,
    forwarded,
  );
  return [state, handle];
}

// What a public method's callers await, and how its job calls it.
/** @throws {CompileError | Error} */
function forward(
  compilation: Mut<Compilation>,
  m: Ref<ClassMember>,
  name: string,
): Forwarded {
  if (m.kind !== "method")
    throw new Error("internal error: an actor forwards only methods");
  const written: Ref<TypeNode | undefined> = m.returnType;
  if (written === undefined)
    throw actorError("macros.actorReturnType", [name], m.start, m.end);
  const promised =
    written.kind === "ref" &&
    written.name === "Promise" &&
    written.args.length === 1;
  const value: Ref<TypeNode> =
    promised && written.kind === "ref" ? written.args[0]! : written;
  const gives =
    value.kind === "ref" && value.name === "void"
      ? undefined
      : cloneTypeNode(value);
  const args = argsOf(m.params);
  return {
    name,
    params: handleParams(compilation, m.params),
    doc: m.doc,
    gives,
    awaited: promised,
    args,
  };
}

// The arguments a job passes on for `params`, each a plain name the call was given.
/** @throws {CompileError} */
function argsOf(params: Ref<Param[]>): string {
  let names: string[] = [];
  for (const p of params) {
    if (p.pattern.kind !== "ident")
      throw actorError("macros.actorParam", [], p.start, p.end);
    const n = p.pattern.name;
    if (n === "this") continue;
    const t: Ref<TypeNode | undefined> = p.type;
    // A borrow can't go with the call to the actor's task, which outlives the caller's frame.
    if (
      t !== undefined &&
      t.kind === "ref" &&
      (t.name === "Ref" || t.name === "Mut")
    )
      throw actorError("macros.actorBorrow", [t.name], t.start, t.end);
    names.push(p.rest ? `...${n}` : n);
  }
  return names.join(", ");
}

// `params` as the handle takes them: the caller's, without `this` and without making fields.
function handleParams(
  compilation: Mut<Compilation>,
  params: Ref<Param[]>,
): Param[] {
  let out: Param[] = [];
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    const copy = renumberParam(cloneParam(p), () => nextId(compilation.ids));
    out.push({ ...copy, modifiers: [], decorators: [] });
  }
  return out;
}

// `m` taking `this: Mut<this>` unless it says how it takes `this`: the state is the actor's own,
// lent to one call at a time.
/** @throws {CompileError | Error} */
function mutableThis(
  compilation: Mut<Compilation>,
  m: Ref<ClassMember>,
): ClassMember {
  let copy = cloneClassMember(m);
  if (copy.kind !== "method") return copy;
  if (copy.params.length > 0 && isThis(copy.params[0]!)) return copy;
  let made = parse("class X { m(this: Mut<this>): void {} }", compilation.ids);
  const c = made.shift();
  if (c === undefined || c.kind !== "class")
    throw new Error("internal error: an actor's 'this' parameter didn't parse");
  const holder = respanStmt(c, { start: m.start, end: m.start });
  if (holder.kind !== "class")
    throw new Error("internal error: an actor's 'this' parameter didn't parse");
  const written: Ref<ClassMember> = holder.members[0]!;
  if (written.kind !== "method")
    throw new Error("internal error: an actor's 'this' parameter didn't parse");
  const self = cloneParam(written.params[0]!);
  markGenerated(compilation.generated, { of: "param", node: self });
  return { ...copy, params: [self, ...copy.params] };
}

function isThis(p: Ref<Param>): boolean {
  return p.pattern.kind === "ident" && p.pattern.name === "this";
}

// The source of the handle's method forwarding `f`, the `i`th, its parameters given after parsing.
// One giving nothing replies `true`. Typed arguments are placed in a one-slot channel so the job
// closure takes ownership of them once rather than borrowing from a repeatable closure.
function forwardSource(f: Ref<Forwarded>, i: usize): string {
  let fields: string[] = [];
  let sent: string[] = [];
  let taken: string[] = [];
  let callArgs: string[] = [];
  for (let j: usize = 0; j < f.params.length; j++) {
    const p: Ref<Param> = f.params[j]!;
    const n = p.pattern.kind === "ident" ? p.pattern.name : "";
    if (p.type !== undefined) {
      fields.push(`a${j}: ${ARG}${i}_${j}`);
      sent.push(`a${j}: ${n}`);
      taken.push(`a${j}: __actorArg${j}`);
      callArgs.push(p.rest ? `...__actorArg${j}` : `__actorArg${j}`);
    } else callArgs.push(p.rest ? `...${n}` : n);
  }
  const hasArgs = fields.length > 0;
  const pack = hasArgs
    ? `const __actorArgs = new Channel<{ ${fields.join("; ")} }>(1);\n    __actorArgs.trySend({ ${sent.join(", ")} });\n    `
    : "";
  const unpack = hasArgs
    ? `const __actorFrom = __actorArgs.clone();\n      const { ${taken.join(", ")} } = (await __actorFrom.receive())!;\n      `
    : "";
  const call = `${f.awaited ? "await " : ""}__actorSelf.${f.name}(${callArgs.join(", ")})`;
  const nothing = f.gives === undefined;
  const gives = nothing ? "boolean" : `${RETURN}${i}`;
  return `async ${f.name}(): Promise<${nothing ? "void" : gives}> {
    const __actorGot = new Channel<{ value: ${gives} }>(1);
    const __actorReply = shared(new __ActorReply<${gives}>(__actorGot.clone()));
    ${pack}await this.__actorJobs.send(async (__actorTaken: ${STATE}): Promise<${STATE}> => {
      const __actorBack = __actorReply.clone();
      ${unpack}let __actorSelf = __actorTaken;
      ${nothing ? `${call};\n      const __actorValue = true` : `const __actorValue = ${call}`};
      __actorBack.ch.trySend({ value: __actorValue });
      return __actorSelf;
    });
    ${nothing ? "" : "return "}await __actorReplied<${gives}>(__actorGot, this.__actorEnd.clone());
  }`;
}

function paramTypeNode(compilation: Mut<Compilation>, p: Ref<Param>): TypeNode {
  const base = renumberTypeNode(cloneTypeNode(p.type!), () =>
    nextId(compilation.ids),
  );
  if (!p.optional || p.default !== undefined) return base;
  const missing: TypeNode = {
    id: nextId(compilation.ids),
    kind: "ref",
    name: "undefined",
    args: [],
    start: p.start,
    end: p.end,
  };
  return {
    id: nextId(compilation.ids),
    kind: "union",
    types: [base, missing],
    start: p.start,
    end: p.end,
  };
}

/** @throws {CompileError | Error} */
function handleClass(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  at: Ref<Expr>,
  stateName: string,
  ctorParams: Param[],
  ctorArgs: string,
  forwarded: Ref<Forwarded[]>,
): Stmt {
  if (d.kind !== "class")
    throw new Error("internal error: an actor's handle is made from a class");
  let methods: string[] = [];
  for (let i: usize = 0; i < forwarded.length; i++)
    methods.push(forwardSource(forwarded[i]!, i));
  const text = `class ${d.name ?? ""} {
  __actorJobs: Channel<(state: ${STATE}) => Promise<${STATE}>>;
  __actorEnd: shared<__ActorEnd>;
  constructor() {
    const __actorEnd = shared(new __ActorEnd());
    this.__actorEnd = __actorEnd.clone();
    this.__actorJobs = __actorStart<${STATE}>(new ${STATE}(${ctorArgs}), __actorEnd);
  }
  ${methods.join("\n  ")}
}`;
  let made = parse(text, compilation.ids);
  if (made.length !== 1 || made[0]!.kind !== "class")
    throw new Error("internal error: an actor's handle didn't parse");
  const whole = made.shift()!;
  made.push(respanStmt(whole, { start: at.start, end: at.end }));
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: made }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident" && n.node.name === STATE)
      rewrites.replace(n.node, { ...n.node, name: stateName });
    if (n.of === "typeNode" && n.node.kind === "ref") {
      const t = n.node;
      if (t.name === STATE)
        rewrites.replaceTypeNode(t, { ...t, name: stateName });
      for (let i: usize = 0; i < forwarded.length; i++) {
        const given: Ref<TypeNode | undefined> = forwarded[i]!.gives;
        if (t.name === `${RETURN}${i}` && given !== undefined)
          rewrites.replaceTypeNode(
            t,
            renumberTypeNode(cloneTypeNode(given), () =>
              nextId(compilation.ids),
            ),
          );
        const params: Ref<Param[]> = forwarded[i]!.params;
        for (let j: usize = 0; j < params.length; j++)
          if (t.name === `${ARG}${i}_${j}` && params[j]!.type !== undefined)
            rewrites.replaceTypeNode(t, paramTypeNode(compilation, params[j]!));
      }
    }
  });
  rebuiltStmts(made, rewrites);
  const parsed = made.shift()!;
  if (parsed.kind !== "class")
    throw new Error("internal error: an actor's handle didn't parse");
  markGenerated(compilation.generated, { of: "stmt", node: parsed });
  // The parameters are the caller's own, so a mistake in one is shown where it is written.
  let members: ClassMember[] = [];
  let next: usize = 0;
  let given = ctorParams;
  for (const m of parsed.members) {
    const c = cloneClassMember(m);
    if (c.kind === "constructor")
      members.push({ ...c, params: given.splice(0, given.length as i64) });
    else if (c.kind === "method") {
      const f: Ref<Forwarded> = forwarded[next]!;
      next++;
      members.push({ ...c, params: f.params.clone(), doc: f.doc });
    } else members.push(c);
  }
  return {
    ...parsed,
    id: nextId(compilation.ids),
    decorators: d.decorators.slice(0, -1),
    doc: d.doc,
    members,
  };
}
