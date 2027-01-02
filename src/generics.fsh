import {
  NEW_TARGET,
  bodyOf,
  type Arenas,
  type BodyId,
  type ClassId,
  type InstanceId,
  type TreeId,
  emptyTables,
  type Instance,
  type Body,
  type ClassInfo,
  sameFunction,
} from "./arenas.fsh";
import {
  cloneSignature,
  declareClass,
  inherited,
  isApart,
  isLifetime,
} from "./classes.fsh";
import { catalogued, CompileError, noted, type Note } from "./diag.fsh";
import { message } from "./messages.fsh";
import type { Declarations, Tables } from "./compilation.fsh";
import { literalValue } from "./narrow.fsh";
import { unsupported } from "./unsupported.fsh";
import { familyMismatch, unsatisfied, type Members } from "./interfaces.fsh";
import type {
  ClassNode,
  Expr,
  Id,
  Param,
  Span,
  TypeMember,
  Stmt,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import {
  checkVariance,
  paramName,
  type BoundResolver,
  placeholders,
  withDefaults,
} from "./resolve.fsh";
import { inferredRef, type Candidate } from "./ownership.fsh";
import { perInstance, perInstanceStandIn, unboxedClosure } from "./typefns.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import {
  INTERIORS,
  ITERATOR,
  TypeSet,
  TypeMap,
  digest,
  isNumeric,
  literalBase,
  type RegexType,
  type CallbackType,
  type FunctionType,
  type Bound,
  type ClassType,
  type InterfaceType,
  type ObjectType,
  type RefType,
  type Type,
  type VariantType,
  type Typing,
} from "./typing.fsh";
import {
  NodeMap,
  NodeSet,
  forEachChild,
  nextId,
  renumberTypeNode,
  Rewrites,
  walkWhile,
  type AnyNode,
  type Ids,
  type SiteTable,
  holdsNode,
} from "./nodes.fsh";
import { declareAs, literalRetyped } from "./unions.fsh";
import {
  cloneClassNode,
  cloneTypeNode,
  cloneTypeParam,
  rebuiltTypeNode,
} from "./rebuild.fsh";

// Generic functions: the placeholders a generic body is checked with at its definition, the
// type arguments a call infers, and the bounds those arguments must satisfy.

// Whether a type holds the placeholder `t`, directly or in a function-typed parameter's bound.
function holdsPlaceholder(typing: Ref<Typing>, given: Type, t: Type): boolean {
  return typing.holdsPart(
    given,
    (u) => {
      if (u === t) return true;
      const r = typeof u === "string" ? undefined : typing.recRef(u);
      if (r === undefined || r.kind !== "param" || r.bound === undefined)
        return false;
      const bound = typing.recRef(r.bound);
      if (bound.kind !== "function") return false;
      for (const b of bound.params)
        if (holdsPlaceholder(typing, b, t)) return true;
      return holdsPlaceholder(typing, bound.returns, t);
    },
    true,
  );
}

function merged2(m: Ref<Map<usize, Bound>>): Map<usize, Bound> {
  let out = new Map<usize, Bound>();
  for (const [k, v] of m) out.set(k, v);
  return out;
}

// A concrete instance's symbol: its name and a hash of its type arguments, rather than a count,
// so it is the same in every program using it. Arguments shown alike get numbered suffixes.
function instanceSymbol<H extends InstancingHost>(
  host: Mut<H>,
  name: string,
  bindings: Ref<Map<string, Type>>,
  symbols: Mut<Set<string>>,
): string {
  let parts: string[] = [];
  for (const [k, t] of bindings)
    parts.push(`${k}=${host.tables.typing.described(t)}`);
  const stem = `${name}#${digest(parts.join(","))}`;
  let symbol = stem;
  for (let n = 1; symbols.has(symbol); n++) symbol = `${stem}.${n}`;
  symbols.add(symbol);
  return symbol;
}

// The call that first asked for an instance, and the instance being checked when it did.
type Cause = { from: InstanceId; start: usize; end: usize };

// How many instances an unending chain keeps at each end when it is longer than twice this.
const KEPT: usize = 5;

// An instance's type arguments as `T = i64`, only those changed from `before`'s when it has
// one, each then with the value it had there.
/** @throws {CompileError} */
function argumentsShown<H extends InstancingHost>(
  host: Mut<H>,
  id: InstanceId,
  before: InstanceId | undefined,
): string {
  const f = cloneSignature(
    bodyOf(host.tables.arenas, host.tables.arenas.instanceOf(id)),
  );
  const bindings = merged(
    host.tables.arenas.instanceOf(id).bindings,
    undefined,
  );
  const earlier =
    before !== undefined
      ? merged(host.tables.arenas.instanceOf(before!).bindings, undefined)
      : new Map<string, Type>();
  let all: string[] = [];
  let changed: string[] = [];
  for (const [k, t] of bindings) {
    if (isApart(k)) continue;
    let name = k.startsWith("comptime ") ? k.slice(9) : k;
    for (let i: usize = 0; i < f.params.length; i++)
      if (k === `#${i}`) name = paramName(f.params[i]!);
    const shown = host.tables.typing.show(t);
    all.push(message("generics.argument", [name, shown]));
    const old = earlier.get(k);
    if (old !== undefined && old !== t)
      changed.push(
        message("generics.argumentWas", [
          name,
          shown,
          host.tables.typing.show(old!),
        ]),
      );
  }
  if (changed.length > 0) return changed.join(", ");
  return all.length > 0 ? all.join(", ") : message("generics.noArguments", []);
}

// How many times a function may lead to itself with a closure around the last one's closure. One
// that does so twice in its body doubles its instances each time, so it never gets to 64 deep.
const WRAPPED: usize = 10;

// Whether `id` was led to by that many instances of its own body, its closure argument holding
// another that holds another, one for each.
function wrapsForever<H extends InstancingHost>(
  host: Ref<H>,
  id: InstanceId,
): boolean {
  const arenas: Ref<Arenas> = host.tables.arenas;
  const instance = arenas.instanceOf(id);
  if (instance.depth <= WRAPPED) return false;
  const typing: Ref<Typing> = host.tables.typing;
  const deep = [...instance.bindings.values()].some(
    (t) => closuresWithin(typing, t) > WRAPPED,
  );
  if (!deep) return false;
  let same: usize = 0;
  let cur: InstanceId | undefined = id;
  for (let i: usize = 0; cur !== undefined && i < 1000; i++) {
    if (sameFunction(arenas, cur!, id)) same++;
    cur =
      host.instancingState.causes.get(cur!)?.from ??
      bodyOf(arenas, arenas.instanceOf(cur!)).closure?.parent;
  }
  return same > WRAPPED;
}

// How many closures are held one in the next in a closure's captures, itself included.
function closuresWithin(
  typing: Ref<Typing>,
  given: Type,
  depth: usize = 0,
): usize {
  if (depth > WRAPPED) return depth;
  const r = typing.recOf(given);
  if (r?.kind === "ref") return closuresWithin(typing, r.to, depth);
  if (r?.kind === "param")
    return r.concrete !== undefined
      ? closuresWithin(typing, r.concrete, depth)
      : depth;
  if (r?.kind !== "closure") return depth;
  let best = depth + 1;
  if (best > WRAPPED) return best;
  for (const f of r.fields) {
    const held = typing.recOf(f.type);
    const kind = held?.kind === "ref" ? typing.kindOf(held.to) : held?.kind;
    if (kind !== "closure" && kind !== "param") continue;
    const nested = closuresWithin(typing, f.type, depth + 1);
    if (nested > best) best = nested;
    if (best > WRAPPED) return best;
  }
  return best;
}

// The instances that led to `id`, innermost first, each as a note at the call that asked for
// it with its type arguments, diffed against the next instance of the same body out, so the
// argument that grows shows. A chain longer than twice KEPT keeps its ends and counts the rest.
/** @throws {CompileError} */
function instanceChain<H extends InstancingHost>(
  host: Mut<H>,
  id: InstanceId,
): Note[] {
  let steps: InstanceId[] = [];
  let starts: usize[] = [];
  let ends: usize[] = [];
  let cur: InstanceId | undefined = id;
  // Bounded, as a cause recorded for an instance made earlier could point back along the chain.
  while (cur !== undefined && steps.length < 1000) {
    const cause = host.instancingState.causes.get(cur!);
    if (cause !== undefined) {
      steps.push(cur!);
      starts.push(cause.start);
      ends.push(cause.end);
      cur = cause.from;
      continue;
    }
    // A closure is checked inside the instance it is written in, which asked for nothing itself.
    const closure = bodyOf(
      host.tables.arenas,
      host.tables.arenas.instanceOf(cur!),
    ).closure === undefined ? undefined : bodyOf(
      host.tables.arenas,
      host.tables.arenas.instanceOf(cur!),
    ).closure.clone();
    cur = closure !== undefined ? closure.parent : undefined;
  }
  const deep = steps.length > 2 * KEPT;
  let out: Note[] = [];
  for (let i: usize = 0; i < steps.length; i++) {
    if (deep && i >= KEPT && i < steps.length - KEPT) continue;
    const body = host.tables.arenas.instanceOf(steps[i]!).body;
    let before: InstanceId | undefined = undefined;
    for (let j = i + 1; j < steps.length && before === undefined; j++)
      if (sameFunction(host.tables.arenas, steps[j]!, steps[i]!))
        before = steps[j]!;
    const shown = argumentsShown(host, steps[i]!, before);
    const name = host.tables.arenas.bodyOf(body).name;
    if (deep && i === steps.length - KEPT)
      out.push(
        noted(
          "generics.instanceAfter",
          [name, shown, `${steps.length - 2 * KEPT}`],
          starts[i]!,
          ends[i]!,
        ),
      );
    else
      out.push(noted("generics.instance", [name, shown], starts[i]!, ends[i]!));
  }
  return out;
}

// A copy of a body's scope, empty when it has none.
function scopeCopy(f: Ref<Body>): Map<string, Type> {
  let out = new Map<string, Type>();
  if (f.scope !== undefined) for (const [n, t] of f.scope) out.set(n, t);
  return out;
}

// A copy of a generic class's declaration.
function named(
  t: Ref<ClassNode & { name: string }>,
): ClassNode & { name: string } {
  return { ...cloneClassNode(t), name: t.name };
}

// std's WeakMap, WeakSet and WeakRef, written over their target's Rc (`WeakMap<Rc<K>, V>`,
// `WeakSet<Rc<K>>`, `WeakRef<Rc<T>>`) and declared over what that Rc holds, so their methods
// take the target's Rc and track its lifetime by its control block.
function weakKeyed(t: Ref<ClassNode & { name: string }>): boolean {
  return (
    t.start >= STD_BASE &&
    (t.name === "WeakMap" || t.name === "WeakSet" || t.name === "WeakRef")
  );
}

// A weak collection's or WeakRef's type arguments as written, its target's Rc taken off; a value
// that isn't an Rc has no counted control block to track weakly.
/** @throws {CompileError} */
function rcKeyed(
  typing: Ref<Typing>,
  template: Ref<ClassNode & { name: string }>,
  args: Type[],
  at: Ref<Span>,
): Type[] {
  if (!weakKeyed(template) || args.length === 0) return args;
  let out = args;
  const key = out[0]!;
  const r = typeof key === "string" ? undefined : typing.rec(key);
  if (r === undefined || r.kind !== "shared" || r.which !== "Rc") {
    if (template.name === "WeakRef")
      throw catalogued(
        "E0107",
        "generics.weakRefTarget",
        [typing.show(key)],
        at.start,
        at.end,
      );
    throw catalogued(
      "E0107",
      "generics.weakKey",
      [template.name, typing.show(key)],
      at.start,
      at.end,
    );
  }
  out[0] = r.of;
  return out;
}

// Unwraps a Ref/Mut borrow to its target type, for checking whether an argument is an Rc.
function unwrappedRc(typing: Ref<Typing>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = typing.rec(t);
  return r.kind === "ref" ? r.to : t;
}

function isRcType(typing: Ref<Typing>, t: Type): boolean {
  const inner = unwrappedRc(typing, t);
  if (typeof inner === "string") return false;
  const r = typing.rec(inner);
  return r.kind === "shared" && r.which === "Rc";
}

// A copy of `a` with `b`'s entries over it, either of which may be missing.
function merged(
  a: Ref<Map<string, Type>> | undefined,
  b: Ref<Map<string, Type>> | undefined,
): Map<string, Type> {
  let out = new Map<string, Type>();
  if (a !== undefined) for (const [n, t] of a) out.set(n, t);
  if (b !== undefined) for (const [n, t] of b) out.set(n, t);
  return out;
}

// The literal type of the first literal argument given for a parameter typed `name`.
function literalArgument(
  typing: Mut<Typing>,
  f: Ref<Body>,
  name: string,
  args: Ref<Expr[]>,
): Type | undefined {
  for (let i: usize = 0; i < f.params.length; i++) {
    const value = i < args.length ? literalValue(args[i]!) : undefined;
    if (value !== undefined && namesParam(f.params[i]!, name))
      return typing.literalType(value);
  }
  return undefined;
}

// So is an array literal of literals given for a `K[]` parameter, as `pick(["a", "b"])` infers
// `"a" | "b"`.
function literalElementsArgument(
  typing: Mut<Typing>,
  f: Ref<Body>,
  name: string,
  args: Ref<Expr[]>,
): Type | undefined {
  for (let i: usize = 0; i < f.params.length && i < args.length; i++) {
    const values = namesElement(f.params[i]!, name)
      ? literalElements(args[i]!)
      : undefined;
    if (values === undefined) continue;
    let parts: Type[] = [];
    for (const v of values) parts.push(typing.literalType(v));
    return typing.unionType(parts);
  }
  return undefined;
}

// So is an object or array literal given for `name`, or an array literal of them for `name[]`,
// whose literal values the bound takes only as literals, as `same(1, { k: 1 })` with
// `V extends { k: K }` infers `{ k: 1 }`.
function literalFieldsArgument(
  typing: Mut<Typing>,
  f: Ref<Body>,
  name: string,
  args: Ref<Expr[]>,
  given: Type,
  bound: Type,
  types: Ref<SiteTable<Type>>,
): Type | undefined {
  for (let i: usize = 0; i < f.params.length && i < args.length; i++) {
    const e: Ref<Expr> = args[i]!;
    let retyped: Type | undefined = undefined;
    if (namesParam(f.params[i]!, name))
      retyped = literalRetyped(typing, e, given, bound, types);
    else if (namesElement(f.params[i]!, name) && e.kind === "array") {
      for (const x of e.elements) {
        if (x === undefined || x.kind === "spread") return undefined;
        const t = literalRetyped(typing, x, given, bound, types);
        if (retyped !== undefined && retyped !== t) return undefined;
        retyped = t;
      }
    } else continue;
    return retyped !== undefined &&
      retyped !== given &&
      typing.fits(retyped, bound)
      ? retyped
      : undefined;
  }
  return undefined;
}

// Whether a parameter is typed as an array of the type parameter `name`.
function namesElement(p: Ref<Param>, name: string): boolean {
  if (p.type === undefined || p.type.kind !== "array") return false;
  return (
    p.type.element.kind === "ref" &&
    p.type.element.name === name &&
    p.type.element.args.length === 0
  );
}

// The values of an array literal holding only literals.
function literalElements(
  e: Ref<Expr>,
): (string | bigint | boolean)[] | undefined {
  if (e.kind !== "array" || e.elements.length === 0) return undefined;
  let out: (string | bigint | boolean)[] = [];
  for (const x of e.elements) {
    const v = x !== undefined ? literalValue(x) : undefined;
    if (v === undefined) return undefined;
    out.push(v);
  }
  return out;
}

// Whether a parameter is typed as the type parameter `name` itself.
function namesParam(p: Ref<Param>, name: string): boolean {
  return (
    p.type !== undefined &&
    p.type.kind === "ref" &&
    p.type.name === name &&
    p.type.args.length === 0
  );
}

// A generic class's placeholders, one set shared by its definition check and its members,
// since each new set would name another instance of the class. They are kept by the class's
// first type parameter, which only its own list holds; a list of none has nothing to share.
/** @throws {CompileError} */
function classPlaceholders<R extends BoundResolver>(
  r: Mut<R>,
  params: TypeParam[],
): Map<string, Type> {
  if (params.length === 0) return new Map<string, Type>();
  const key = cloneTypeParam(params[0]!);
  const found = r.tables.classScopes.get(key);
  if (found !== undefined) return found;
  const made = placeholders(r, params, undefined, undefined, true);
  r.tables.classScopes.set(cloneTypeParam(key), made);
  return r.tables.classScopes.get(key)!;
}

// A body's type parameters, leaving out its lifetimes.
export function typeParamsOf(f: Ref<Body>): TypeParam[] {
  let out: TypeParam[] = [];
  if (f.typeParams !== undefined)
    for (const p of f.typeParams)
      if (!isLifetime(p)) out.push(cloneTypeParam(p));
  return out;
}

function isArrayNode(n: Ref<TypeNode>): boolean {
  if (n.kind === "array") return true;
  if (n.kind === "operator" && n.op === "readonly")
    return isArrayNode(n.type);
  return (
    n.kind === "ref" &&
    (n.name === "Array" || n.name === "ReadonlyArray") &&
    n.args.length === 1
  );
}

// Binds the type parameters a function type names against a callable's parameters, return type,
// and error type (from its `throws` or the future/Promise it returns, inferring `never` for a
// non-throwing callable).
/** @throws {CompileError} */
function inferCallable(
  tables: Mut<Tables>,
  declared: Ref<Declarations>,
  nodeParams: Ref<Param[]>,
  nodeReturns: Ref<TypeNode>,
  nodeThrows: Ref<TypeNode | undefined>,
  params: Ref<Type[]>,
  returns: Type,
  thrownIn: Type | undefined,
  names: Ref<Set<string>>,
  bindings: Mut<Map<string, Type>>,
  at: Ref<Span>,
  argRest = false,
): void {
  const hasRest =
    nodeParams.length > 0 && nodeParams[nodeParams.length - 1]!.rest;
  const variadicRest =
    hasRest &&
    nodeParams[nodeParams.length - 1]!.type !== undefined &&
    !isArrayNode(nodeParams[nodeParams.length - 1]!.type!);
  const fixed: usize = variadicRest ? nodeParams.length - 1 : nodeParams.length;
  for (let i: usize = 0; i < fixed && i < params.length; i++) {
    if (nodeParams[i]!.type !== undefined)
      infer(
        tables,
        declared,
        nodeParams[i]!.type!,
        params[i]!,
        names,
        bindings,
        at,
      );
  }
  if (variadicRest && fixed <= params.length) {
    let restTuple: ObjectType;
    if (argRest && params.length > fixed) {
      const lastArg = tables.typing.recOf(params[params.length - 1]!);
      const restElem = lastArg?.kind === "array" ? lastArg.element : undefined;
      const head = params.slice(fixed as i64, -1);
      const headLen = head.length;
      restTuple = tables.typing.tupleType(head, headLen, restElem);
    } else {
      restTuple = tables.typing.tupleType(params.slice(fixed as i64));
    }
    infer(
      tables,
      declared,
      nodeParams[nodeParams.length - 1]!.type!,
      restTuple,
      names,
      bindings,
      at,
    );
  }
  infer(tables, declared, nodeReturns, returns, names, bindings, at);
  let thrown = thrownIn;
  if (thrown === undefined) {
    const ret = tables.typing.recOf(returns);
    if (ret?.kind === "future") thrown = ret.throws;
    else if (tables.typing.promiseElement(returns) !== undefined)
      thrown = tables.typing.promiseThrows(returns);
  }
  if (nodeThrows !== undefined) {
    infer(
      tables,
      declared,
      nodeThrows,
      thrown ?? "never",
      names,
      bindings,
      at,
    );
  }
}

// Binds the type parameters `node` names by matching it against an argument's type, looking
// through the check's type aliases.
/** @throws {CompileError} */
export function infer(
  tables: Mut<Tables>,
  declared: Ref<Declarations>,
  node: Ref<TypeNode>,
  arg: Type,
  names: Ref<Set<string>>,
  bindings: Mut<Map<string, Type>>,
  at: Ref<Span>,
): void {
  arg = tables.typing.unfold(arg);
  // `Pair<T>` naming a generic alias matches what the alias stands for, its parameters given
  // as written.
  const alias =
    node.kind === "ref" && node.args.length > 0 && !names.has(node.name)
      ? declared.aliases.get(node.name)
      : undefined;
  if (
    node.kind === "ref" &&
    alias !== undefined &&
    alias.typeParams.length === node.args.length &&
    !tables.expanding.has(alias.name)
  ) {
    let given = new Map<string, TypeNode>();
    for (let i: usize = 0; i < alias.typeParams.length; i++)
      given.set(alias.typeParams[i]!.name, cloneTypeNode(node.args[i]!));
    const name = alias.name;
    const body = substituted(tables.ids, alias.type, given);
    tables.expanding.add(name);
    try {
      infer(tables, declared, body, arg, names, bindings, at);
    } finally {
      tables.expanding.delete(name);
    }
  }
  if (node.kind === "ref" && node.args.length === 0 && names.has(node.name)) {
    arg = tables.typing.widenEnum(arg);
    const earlier = bindings.get(node.name);
    // A closure meeting T already decided as the stored callable it fits is boxed into it, as one
    // given first is boxed where the body holds T in a type argument.
    const heldArg = tables.typing.heldArgument(arg);
    if (earlier !== undefined && tables.typing.sameCallable(earlier, heldArg))
      return;
    const heldEarlier =
      earlier !== undefined ? tables.typing.heldArgument(earlier) : undefined;
    if (
      heldEarlier !== undefined &&
      tables.typing.sameCallable(heldEarlier, arg)
    ) {
      bindings.set(node.name, arg);
      return;
    }
    // A literal and its base type, as a string literal and a callback taking a string give,
    // agree on the base type, as TypeScript widens them.
    if (
      earlier !== undefined &&
      earlier !== arg &&
      tables.typing.widenLet(literalBase(tables.typing, earlier)) ===
        tables.typing.widenLet(literalBase(tables.typing, arg))
    ) {
      bindings.set(
        node.name,
        tables.typing.widenLet(literalBase(tables.typing, arg)),
      );
      return;
    }
    // `never` yields to any other type given beside it, as the bottom type fits every type.
    if (earlier === "never") {
      bindings.set(node.name, arg);
      return;
    }
    if (earlier !== undefined && arg === "never") return;
    // An `unknown` takes whatever else is given beside it, as TypeScript infers it.
    if (
      earlier !== undefined &&
      tables.typing.isUnknown(earlier) &&
      tables.typing.fits(arg, earlier)
    )
      return;
    if (
      earlier !== undefined &&
      tables.typing.isUnknown(arg) &&
      tables.typing.fits(earlier, arg)
    ) {
      bindings.set(node.name, arg);
      return;
    }
    if (
      earlier !== undefined &&
      tables.typing.paramTarget(earlier) !== tables.typing.paramTarget(arg) &&
      !(
        tables.typing.sameLowered(earlier, arg) &&
        tables.typing.sameLowered(arg, earlier)
      )
    ) {
      throw catalogued(
        "E0104",
        "generics.conflictingArgument",
        [node.name, tables.typing.show(earlier), tables.typing.show(arg)],
        at.start,
        at.end,
      );
    }
    bindings.set(node.name, arg);
    return;
  }
  const a = typeof arg === "string" ? undefined : tables.typing.rec(arg);
  // `T | null`, `Option<T>` and `T | string` against a value: the members the written ones
  // already cover say nothing, and the rest are T, as TypeScript infers. Absence alone gives no T.
  const option =
    node.kind === "ref" &&
    node.name === "Option" &&
    node.args.length === 1 &&
    !names.has(node.name);
  const members = writtenMembers(node, option);
  if (members !== undefined) {
    // The one member naming a type parameter decides it, from what the others don't cover.
    let open: usize | undefined = undefined;
    let opens: usize = 0;
    for (let i: usize = 0; i < members.length; i++) {
      if (
        !holdsNode(
          { of: "typeNode", node: members[i]! },
          (x) =>
            x.of === "typeNode" &&
            x.node.kind === "ref" &&
            names.has(x.node.name),
        )
      )
        continue;
      opens++;
      open = i;
    }
    if (opens !== 1 || open === undefined) return;
    let given: Type[] = [];
    if (a !== undefined && a.kind === "union")
      for (const m of a.members) given.push(m);
    else given.push(arg);
    let rest: Type[] = [];
    for (const m of given) {
      if (option && m === "null") continue;
      let covered = false;
      for (let i: usize = 0; i < members.length; i++)
        if (i !== open && covers(tables.typing, members[i]!, m)) covered = true;
      if (!covered) rest.push(m);
    }
    // Where nothing else decides T, a call with every member covered takes T from them all.
    if (rest.length === 0 && names.has(COVERED))
      for (const m of given) if (!(option && m === "null")) rest.push(m);
    if (rest.length > 0) {
      const given =
        rest.length === 1 ? rest[0]! : tables.typing.unionType(rest);
      infer(tables, declared, members[open]!, given, names, bindings, at);
    }
    return;
  }
  // `Ref<T>` against a value or a reference borrows a T.
  if (
    node.kind === "ref" &&
    (node.name === "Ref" || node.name === "Mut") &&
    node.args.length >= 1 &&
    !names.has(node.name)
  ) {
    infer(
      tables,
      declared,
      node.args[0]!,
      a?.kind === "ref" ? a.to : arg,
      names,
      bindings,
      at,
    );
    return;
  }
  // A function type against a closure, function type, or boxed callable binds through its
  // parameters, what it gives, and what it throws.
  if (node.kind === "function") {
    if (a?.kind === "closure") {
      inferCallable(
        tables,
        declared,
        node.params,
        node.returns,
        node.throws,
        a.params,
        a.returns,
        a.throws,
        names,
        bindings,
        at,
        a.rest === true,
      );
      return;
    }
    if (a?.kind === "function") {
      inferCallable(
        tables,
        declared,
        node.params,
        node.returns,
        node.throws,
        a.params,
        a.returns,
        a.throws,
        names,
        bindings,
        at,
        a.rest === true,
      );
      return;
    }
    if (a?.kind === "dyn" && tables.typing.callableOf.has(a.of)) {
      const fn = tables.typing.rec(tables.typing.callableOf.get(a.of)!);
      inferCallable(
        tables,
        declared,
        node.params,
        node.returns,
        node.throws,
        fn.params,
        fn.returns,
        fn.throws,
        names,
        bindings,
        at,
        fn.rest === true,
      );
      return;
    }
  }
  // `Ptr<T>` against a raw pointer points at a T.
  if (
    node.kind === "ref" &&
    (node.name === "Ptr" || node.name === "MutPtr") &&
    node.args.length === 1 &&
    !names.has(node.name)
  ) {
    if (a?.kind === "pointer")
      infer(tables, declared, node.args[0]!, a.to, names, bindings, at);
    return;
  }
  // `Lock<T>` against a Lock holds a T.
  if (
    node.kind === "ref" &&
    INTERIORS.has(node.name) &&
    node.args.length === 1 &&
    !names.has(node.name)
  ) {
    if (a?.kind === "interior" && a.which === node.name)
      infer(tables, declared, node.args[0]!, a.of, names, bindings, at);
    return;
  }
  if (
    node.kind === "ref" &&
    node.name === "Channel" &&
    node.args.length === 1 &&
    !names.has(node.name)
  ) {
    if (a?.kind === "block" && a.which === "Channel")
      infer(tables, declared, node.args[0]!, a.of, names, bindings, at);
    return;
  }
  // `Map<K, V>` and `Set<T>` against one match their key and value types.
  if (
    node.kind === "ref" &&
    (node.name === "Map" || node.name === "Set") &&
    !names.has(node.name)
  ) {
    if (
      a !== undefined &&
      a.kind === "map" &&
      a.set === (node.name === "Set") &&
      a.dict !== true
    ) {
      if (node.args.length > 0)
        infer(tables, declared, node.args[0]!, a.key, names, bindings, at);
      if (node.args.length > 1)
        infer(tables, declared, node.args[1]!, a.value, names, bindings, at);
    }
    return;
  }
  // `Record<string, V>` and `{ [k: string]: V }` against a dictionary match its value type.
  if (a !== undefined && a.kind === "map" && a.dict === true) {
    if (
      node.kind === "ref" &&
      node.name === "Record" &&
      node.args.length === 2 &&
      !names.has(node.name)
    ) {
      infer(tables, declared, node.args[1]!, a.value, names, bindings, at);
      return;
    }
    if (node.kind === "object" && node.members.length === 1) {
      for (const m of node.members) {
        if (m.kind !== "index") continue;
        infer(tables, declared, m.type, a.value, names, bindings, at);
        return;
      }
    }
  }
  if (
    node.kind === "ref" &&
    (node.name === "shared" || node.name === "Rc" || node.name === "Weak") &&
    node.args.length === 1 &&
    !names.has(node.name)
  ) {
    if (a?.kind === "shared" && a.which === node.name)
      infer(tables, declared, node.args[0]!, a.of, names, bindings, at);
    return;
  }
  // `Box<T>` against `Box<i64>` matches the type arguments.
  if (
    node.kind === "ref" &&
    a?.kind === "class" &&
    a.generic?.name === node.name
  ) {
    for (
      let i: usize = 0;
      i < node.args.length && i < a.generic!.args.length;
      i++
    ) {
      const n: Ref<TypeNode> = node.args[i]!;
      const given = a.generic!.args[i]!;
      // A weak collection or WeakRef holds the type its target's Rc holds.
      const unkeyed =
        i === 0 &&
        (node.name === "WeakMap" ||
          node.name === "WeakSet" ||
          node.name === "WeakRef") &&
        n.kind === "ref" &&
        n.name === "Rc" &&
        n.args.length === 1 &&
        tables.typing.kindOf(given) !== "shared";
      if (unkeyed && n.kind === "ref")
        infer(tables, declared, n.args[0]!, given, names, bindings, at);
      else infer(tables, declared, n, given, names, bindings, at);
    }
    return;
  }
  // `Dyn<I>` against a Dyn matches the interface it holds.
  if (
    node.kind === "ref" &&
    node.name === "Dyn" &&
    node.args.length === 1 &&
    !names.has("Dyn") &&
    a?.kind === "dyn"
  ) {
    infer(tables, declared, node.args[0]!, a.of, names, bindings, at);
    return;
  }
  // So does a generic interface, given as one or held by a Dyn of one.
  const held = a?.kind === "dyn" ? a.of : arg;
  const trait = typeof held === "string" ? undefined : tables.typing.rec(held);
  if (
    node.kind === "ref" &&
    trait?.kind === "interface" &&
    trait.generic?.name === node.name
  ) {
    for (
      let i: usize = 0;
      i < node.args.length && i < trait.generic!.args.length;
      i++
    )
      infer(
        tables,
        declared,
        node.args[i]!,
        trait.generic!.args[i]!,
        names,
        bindings,
        at,
      );
    return;
  }
  // `Promise<T>` against a promise matches what it gives.
  if (
    node.kind === "ref" &&
    node.name === "Promise" &&
    node.args.length === 1 &&
    !names.has(node.name)
  ) {
    const gives =
      a?.kind === "future" ? a.gives : tables.typing.promiseElement(arg);
    if (gives !== undefined)
      infer(tables, declared, node.args[0]!, gives, names, bindings, at);
    return;
  }
  // `Generator<T>` against a generator matches what it yields.
  // A parameter of a generator interface, or one standing for a generator, yields too.
  if (
    node.kind === "ref" &&
    node.name === "Generator" &&
    node.args.length >= 1 &&
    tables.typing.yieldsOf(arg) !== undefined
  ) {
    const given = tables.typing.yieldsOf(arg)!;
    infer(tables, declared, node.args[0]!, given, names, bindings, at);
    return;
  }
  // `Iterable<T>` against anything a loop reads matches what it reads.
  if (
    node.kind === "ref" &&
    node.name === "Iterable" &&
    node.args.length === 1 &&
    !names.has(node.name) &&
    tables.typing.iteratedBy(arg) !== undefined
  ) {
    const given = tables.typing.iteratedBy(arg)!;
    infer(tables, declared, node.args[0]!, given, names, bindings, at);
    return;
  }
  if (
    node.kind === "ref" &&
    node.name === "AsyncGenerator" &&
    node.args.length >= 1 &&
    tables.typing.yieldsOf(arg, true) !== undefined
  ) {
    const given = tables.typing.yieldsOf(arg, true)!;
    infer(tables, declared, node.args[0]!, given, names, bindings, at);
    return;
  }
  // `FixedArray<T, N>` against a fixed array matches its element type.
  if (
    node.kind === "ref" &&
    node.name === "FixedArray" &&
    node.args.length === 2 &&
    a?.kind === "fixed"
  ) {
    infer(tables, declared, node.args[0]!, a.element, names, bindings, at);
    return;
  }
  if (
    node.kind === "operator" &&
    node.op === "readonly" &&
    node.type.kind === "tuple"
  ) {
    infer(tables, declared, node.type, arg, names, bindings, at);
    return;
  }
  // `[A, B]` against a tuple of its length matches element by element.
  // An optional element matches what it holds when there, and a rest element the tuple's array
  // or, for a variadic tuple spread `[...T, U]`, the corresponding slice of the tuple.
  if (node.kind === "tuple" && tables.typing.isTuple(arg)) {
    let fixed: usize = 0;
    let restCount: usize = 0;
    let restAt: usize | undefined = undefined;
    for (let i: usize = 0; i < node.elements.length; i++) {
      if (!node.elements[i]!.rest) fixed++;
      else {
        restCount++;
        if (restAt === undefined) restAt = i;
      }
    }
    const elements = tables.typing.elementsOf(arg as ObjectType);
    const tupleRest = tables.typing.rec(arg as ObjectType).rest;
    const tail = tables.typing.tailOf(arg as ObjectType);
    if (
      restCount === 1 &&
      restAt !== undefined &&
      !isArrayNode(node.elements[restAt]!.type)
    ) {
      const lead = restAt;
      const trail = node.elements.length - 1 - restAt;
      if (
        tupleRest === undefined &&
        tail.length === 0 &&
        elements.length >= lead + trail
      ) {
        for (let i: usize = 0; i < lead; i++) {
          const e = elements[i]!;
          if (node.elements[i]!.optional && e === "null") continue;
          const given = node.elements[i]!.optional
            ? tables.typing.withoutNull(e)
            : e;
          infer(
            tables,
            declared,
            node.elements[i]!.type,
            given,
            names,
            bindings,
            at,
          );
        }
        const midEnd = elements.length - trail;
        for (let i: usize = 0; i < trail; i++) {
          infer(
            tables,
            declared,
            node.elements[restAt + 1 + i]!.type,
            elements[midEnd + i]!,
            names,
            bindings,
            at,
          );
        }
        const middle = elements.slice(lead as i64, midEnd as i64);
        const midTuple = tables.typing.tupleType(middle);
        infer(
          tables,
          declared,
          node.elements[restAt]!.type,
          midTuple,
          names,
          bindings,
          at,
        );
        return;
      }
      if (
        tupleRest !== undefined &&
        elements.length >= lead &&
        tail.length >= trail
      ) {
        for (let i: usize = 0; i < lead; i++) {
          infer(
            tables,
            declared,
            node.elements[i]!.type,
            elements[i]!,
            names,
            bindings,
            at,
          );
        }
        const tailMidEnd = tail.length - trail;
        for (let i: usize = 0; i < trail; i++) {
          infer(
            tables,
            declared,
            node.elements[restAt + 1 + i]!.type,
            tail[tailMidEnd + i]!,
            names,
            bindings,
            at,
          );
        }
        const midElems = elements.slice(lead as i64);
        const midLen = midElems.length;
        const midTail = tail.slice(0, tailMidEnd as i64);
        const midTuple = tables.typing.tupleType(
          midElems,
          midLen,
          tupleRest,
          false,
          midTail,
        );
        infer(
          tables,
          declared,
          node.elements[restAt]!.type,
          midTuple,
          names,
          bindings,
          at,
        );
        return;
      }
    }
    if (
      elements.length === fixed &&
      fixed < node.elements.length === (tupleRest !== undefined)
    ) {
      // An optional element left out says nothing about its type.
      let k: usize = 0;
      for (const n of node.elements) {
        if (n.rest) continue;
        const e = elements[k]!;
        k++;
        if (n.optional && e === "null") continue;
        const given = n.optional ? tables.typing.withoutNull(e) : e;
        infer(tables, declared, n.type, given, names, bindings, at);
      }
      if (restAt !== undefined) {
        const array = tables.typing.arrayType(tupleRest!);
        infer(
          tables,
          declared,
          node.elements[restAt]!.type,
          array,
          names,
          bindings,
          at,
        );
      }
      return;
    }
  }
  // `T[]` and `Array<T>` against an array match its element type.
  // An empty literal's `never` elements say nothing about the element type.
  if (a !== undefined && a.kind === "array") {
    if (node.kind === "array") {
      if (a.element !== "never")
        infer(tables, declared, node.element, a.element, names, bindings, at);
      return;
    }
    if (
      node.kind === "ref" &&
      node.name === "Array" &&
      node.args.length === 1
    ) {
      if (a.element !== "never")
        infer(tables, declared, node.args[0]!, a.element, names, bindings, at);
      return;
    }
  }
  if (node.kind !== "object" || typeof arg === "string") return;
  for (const m of node.members) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.type === undefined
    )
      continue;
    const found = tables.typing.field(arg, m.name);
    if (found !== undefined)
      infer(tables, declared, m.type, found.type, names, bindings, at);
  }
}

// The members of a union as written, or of `Option<T>`, the one it holds.
function writtenMembers(
  node: Ref<TypeNode>,
  option: boolean,
): Ref<TypeNode[]> | undefined {
  if (node.kind === "union") return node.types;
  if (node.kind === "ref" && option) return node.args;
  return undefined;
}

// Marks the names of a second inference, for type parameters the first left undecided.
const COVERED = "#covered";

// Whether a member of a union as written already covers a member of the union an argument is.
function covers(typing: Mut<Typing>, n: Ref<TypeNode>, m: Type): boolean {
  if (n.kind === "ref") {
    // `show` names an f64 as TypeScript does, `number`.
    const name = n.name === "f64" ? "number" : n.name;
    return (
      n.args.length === 0 &&
      (m === "null"
        ? name === "null" || name === "undefined"
        : name === typing.show(m) || name === typing.show(typing.widenLet(m)))
    );
  }
  if (n.kind !== "literal" || typeof m === "string") return false;
  const r = typing.rec(m);
  if (r.kind !== "literal") return false;
  return literalIs(n.value, r.value);
}

function literalIs(v: Ref<Expr>, value: string | bigint | boolean): boolean {
  if (v.kind === "string") return v.value === value;
  if (v.kind === "bool") return v.value === value;
  if (v.kind === "bigint") return v.value === value;
  if (v.kind === "int") return v.value === value;
  return false;
}

// A type written with some names standing for other types, as an alias's body with its
// parameters given.
// The copy is renumbered before its names are replaced, so what the replacing records is the
// copy's, never the alias's own nodes.
export function substituted(
  ids: Mut<Ids>,
  node: Ref<TypeNode>,
  given: Ref<Map<string, TypeNode>>,
): TypeNode {
  const copy = renumberTypeNode(cloneTypeNode(node), () => nextId(ids));
  let rewrites = new Rewrites();
  walkWhile({ of: "typeNode", node: copy }, (n) => {
    if (n.of !== "typeNode") return true;
    const t = n.node;
    if (t.kind !== "ref" || t.args.length !== 0) return true;
    const by = given.get(t.name);
    if (by === undefined) return true;
    rewrites.replaceTypeNode(t, by);
    return false;
  });
  return rebuiltTypeNode(copy, rewrites);
}

// Whether `type` satisfies a non-interface constraint `bound`, allowing tuples to satisfy
// `E[]`, `readonly E[]`, and rest-tuple bounds such as `[i64, ...unknown[]]`.
function fitsBound(typing: Mut<Typing>, type: Type, bound: Type): boolean {
  if (typing.fits(type, bound)) return true;
  let target = bound;
  let boundReadonly = false;
  const br = typing.recOf(target);
  if (br?.kind === "ref" && !br.mutable) {
    const inner = typing.recOf(br.to);
    if (inner?.kind === "array") {
      target = br.to;
      boundReadonly = true;
      if (typing.fits(type, target)) return true;
    }
  } else if (br?.kind === "array" && br.readonly === true) {
    boundReadonly = true;
  }
  const tr = typing.recOf(type);
  const effectiveTarget = typing.recOf(target);
  if (effectiveTarget?.kind === "array") {
    if (tr?.kind === "array") {
      if (tr.readonly === true && !boundReadonly) return false;
      return typing.fits(tr.element, effectiveTarget.element);
    }
    if (tr?.kind === "ref" && !tr.mutable) {
      if (!boundReadonly) return false;
      const inner = typing.recOf(tr.to);
      if (inner?.kind === "array")
        return typing.fits(inner.element, effectiveTarget.element);
    }
  }
  if (!typing.isTuple(type)) return false;
  const tup = type as ObjectType;
  const tupRec = typing.rec(tup);
  const elems = typing.elementsOf(tup);
  const tail = typing.tailOf(tup);
  if (effectiveTarget?.kind === "array") {
    const elem = effectiveTarget.element;
    for (const e of elems) if (!typing.fits(e, elem)) return false;
    if (tupRec.rest !== undefined && !typing.fits(tupRec.rest, elem))
      return false;
    for (const e of tail) if (!typing.fits(e, elem)) return false;
    return true;
  }
  if (typing.isTuple(target)) {
    const bTup = target as ObjectType;
    const bRec = typing.rec(bTup);
    if (bRec.rest === undefined) return false;
    const bElems = typing.elementsOf(bTup);
    const bTail = typing.tailOf(bTup);
    if (tupRec.rest === undefined) {
      if (elems.length < bElems.length + bTail.length) return false;
      const req = tupRec.required ?? elems.length;
      if (req < (bRec.required ?? bElems.length) + bTail.length) return false;
      for (let i: usize = 0; i < bElems.length; i++)
        if (!typing.fits(elems[i]!, bElems[i]!)) return false;
      const tailStart = elems.length - bTail.length;
      for (let i: usize = bElems.length; i < tailStart; i++)
        if (!typing.fits(elems[i]!, bRec.rest)) return false;
      for (let i: usize = 0; i < bTail.length; i++)
        if (!typing.fits(elems[tailStart + i]!, bTail[i]!)) return false;
      return true;
    }
    if (elems.length < bElems.length || tail.length < bTail.length)
      return false;
    for (let i: usize = 0; i < bElems.length; i++)
      if (!typing.fits(elems[i]!, bElems[i]!)) return false;
    for (let i: usize = bElems.length; i < elems.length; i++)
      if (!typing.fits(elems[i]!, bRec.rest)) return false;
    if (!typing.fits(tupRec.rest, bRec.rest)) return false;
    const tailKeep = tail.length - bTail.length;
    for (let i: usize = 0; i < tailKeep; i++)
      if (!typing.fits(tail[i]!, bRec.rest)) return false;
    for (let i: usize = 0; i < bTail.length; i++)
      if (!typing.fits(tail[tailKeep + i]!, bTail[i]!)) return false;
    return true;
  }
  return false;
}

// A type argument must satisfy its parameter's bound: an interface by shape, an object type
// by fitting it.
/** @throws {CompileError} */
export function checkBound(
  type: Type,
  bound: Type,
  members: Mut<Members>,
  at: Ref<Span>,
) {
  const trait =
    typeof bound === "string" ? undefined : members.typingView().rec(bound);
  const interfaced = trait !== undefined && trait.kind === "interface";
  const reason = interfaced
    ? unsatisfied(type, bound as InterfaceType, members, {
        start: at.start,
        end: at.end,
      })
    : fitsBound(members.typing(), type, bound)
      ? undefined
      : "";
  if (reason === undefined) return;
  throw reason !== ""
    ? catalogued(
        "E0107",
        "generics.constraintBecause",
        [
          members.typingView().show(type),
          members.typingView().show(bound),
          reason,
        ],
        at.start,
        at.end,
      )
    : catalogued(
        "E0107",
        "generics.constraint",
        [members.typingView().show(type), members.typingView().show(bound)],
        at.start,
        at.end,
      );
}

// std:mmap's `PlainData` bound holds a type argument to a type any bytes are a valid value of,
// since a mapped view reads a file's bytes as it: a number, a `@c` struct (whose fields its own
// layout checks), or a fixed array of those. A placeholder passes, as each instance checks again.
/** @throws {CompileError} */
function checkPlainData(
  tables: Ref<Tables>,
  constraint: Ref<TypeNode>,
  type: Type,
  at: Ref<Span>,
) {
  if (
    constraint.kind !== "ref" ||
    constraint.name.replace(/-fsh\d+$/, "") !== "PlainData" ||
    stdModuleAt(tables.files, constraint.start) !== "std:mmap"
  )
    return;
  if (!plainData(tables.typing, type))
    throw catalogued(
      "E0107",
      "generics.mmapPlainData",
      [tables.typing.show(type)],
      at.start,
      at.end,
    );
}

function plainData(typing: Ref<Typing>, t: Type): boolean {
  if (isNumeric(t)) return true;
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  if (r.kind === "param")
    return r.concrete === undefined || plainData(typing, r.concrete);
  if (r.kind === "fixed") return plainData(typing, r.element);
  return r.kind === "class" && r.c === true;
}

// Whether `t` has no type parameter in it, as `fishc layout` asks of the instances a program has.
export function isConcrete(typing: Ref<Typing>, t: Type): boolean {
  let c = new Concreteness();
  return c.concrete(typing, t);
}

// Whether a type has no type parameter in it, so its instance can be compiled. Results for
// compound types are cached so nested types are not re-walked; recursive class cycles avoid
// caching tentative `true` results while an enclosing cycle is still open.
class Concreteness {
  private cache = new TypeMap<Type, boolean>();
  private visiting = new TypeSet<ClassType>();
  private cycleHits: usize = 0;

  invalidate(this: Mut<this>): void {
    this.cache.clear();
  }

  concrete(this: Mut<this>, typing: Ref<Typing>, t: Type): boolean {
    if (typeof t === "string") return true;
    const cached = this.cache.get(t);
    if (cached !== undefined) return cached;
    const r = typing.rec(t);
    if (r.kind === "literal" || r.kind === "pattern") return true;
    // An interface describes values without being one, so only a definition check holds one.
    if (r.kind === "param" || r.kind === "interface" || r.kind === "function")
      return false;
    if (r.kind === "dyn" || r.kind === "regex") return true;
    if (r.kind === "closure" || r.kind === "generator" || r.kind === "future")
      return r.concrete;
    if (r.kind === "class") {
      // A class may name itself in its base's type arguments, as `N extends Base<N>` does.
      if (this.visiting.has(t as ClassType)) {
        this.cycleHits++;
        return true;
      }
      const before = this.cycleHits;
      this.visiting.add(t as ClassType);
      let res = true;
      try {
        if (r.generic !== undefined) {
          for (const a of r.generic.args)
            if (res && !this.concrete(typing, a)) res = false;
        }
        if (res && r.base !== undefined && !this.concrete(typing, r.base))
          res = false;
      } finally {
        this.visiting.delete(t as ClassType);
      }
      if (!res || this.cycleHits === before || this.visiting.size === 0)
        this.cache.set(t, res);
      return res;
    }
    const before = this.cycleHits;
    let res = true;
    // A type holding itself through an array is as concrete as the type arguments it was made with.
    const tied = typing.tiedBy(t);
    if (tied !== undefined)
      res = this.allConcrete(typing, typing.rec(tied).args);
    else if (r.kind === "union") res = this.allConcrete(typing, r.members);
    else if (r.kind === "ref" || r.kind === "pointer")
      res = this.concrete(typing, r.to);
    else if (r.kind === "handle")
      res =
        this.concrete(typing, r.gives) &&
        (r.throws === undefined || this.concrete(typing, r.throws));
    else if (r.kind === "interior" || r.kind === "shared" || r.kind === "block")
      res = this.concrete(typing, r.of);
    else if (r.kind === "array" || r.kind === "fixed")
      res = this.concrete(typing, r.element);
    else if (r.kind === "map")
      res = this.concrete(typing, r.key) && this.concrete(typing, r.value);
    else if (r.kind === "recursive") res = this.allConcrete(typing, r.args);
    else if (r.kind === "variant") {
      for (const a of r.args) if (res && !this.concrete(typing, a)) res = false;
      for (const f of r.fields)
        if (res && !this.concrete(typing, f.type)) res = false;
    } else {
      for (const f of r.fields)
        if (res && !this.concrete(typing, f.type)) res = false;
    }
    if (!res || this.cycleHits === before || this.visiting.size === 0)
      this.cache.set(t, res);
    return res;
  }

  private allConcrete(
    this: Mut<this>,
    typing: Ref<Typing>,
    ts: Ref<Type[]>,
  ): boolean {
    for (const t of ts) if (!this.concrete(typing, t)) return false;
    return true;
  }
}

// What instantiating needs from the checker.
export interface InstancingHost {
  tables: Tables;
  // Who an instance asked for now is asked for by: the instance being checked, the class being
  // settled as `CLASS_ASKER` plus its id, or 0 for the program itself.
  asker(): usize;
  decls: Declarations;
  /** @throws {CompileError} */
  resolveType(t: TypeNode): Type;
  /** @throws {CompileError} */
  paramType(this: Mut<this>, p: Ref<Param>, property: boolean): Type;
  /** @throws {CompileError} */
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type;
  // A type in a body's own signature, where its parameter names shadow top-level ones.
  /** @throws {CompileError} */
  resolveSigned(
    this: Mut<this>,
    f: BodyId,
    scope: Ref<Map<string, Type>>,
    t: Ref<TypeNode>,
  ): Type;
  // A body's parameter's type, in its signature.
  /** @throws {CompileError} */
  paramTypeIn(
    this: Mut<this>,
    f: BodyId,
    scope: Ref<Map<string, Type>>,
    i: usize,
  ): Type;
  members(this: Mut<this>): Members;
  instancingState: InstancingState;
  // The instance being checked, which new instantiations count their depth from.
  checking(): InstanceId | undefined;
  // The type parameters of the generic class a body belongs to, if any.
  /** @throws {CompileError} */
  classParams(f: Ref<Body>): TypeParam[];
  // A comptime parameter's argument, computed while compiling, as the literal type of its value.
  /** @throws {CompileError} */
  comptimeArgument(this: Mut<this>, arg: Ref<Expr>): Type;
  // The error a body's check failed with, when it did.
  failure(f: Ref<Body>): CompileError | undefined;
  /** @throws {CompileError} */
  replaced(this: Mut<this>, t: Type, swap: Ref<TypeMap<Type, Type>>): Type;
  // Marks a class as reached in reachable-only build mode so its lifecycle members are settled.
  reachClass(this: Mut<this>, body: BodyId): void;
}

// The instances of every body: one for a plain function, and for a generic one, its
// definition check plus one per set of type arguments its calls need.
// The binding a comptime parameter's value is kept under, beside the type parameters'.
/** @throws {CompileError} */
export function comptimeName(p: Ref<Param>): string {
  return `comptime ${paramName(p)}`;
}

// The instances made so far and what making them worked out, kept by the host between uses.
// Where a class's ids start among those that ask for instances.
export const CLASS_ASKER: usize = 1 << 40;

// Whether a body, or the one it is an instance's copy of, is checked only per instance.
export function perInstanceBody(
  tables: Ref<Tables>,
  state: Ref<InstancingState>,
  id: BodyId,
): boolean {
  const f = tables.arenas.bodyOf(id);
  if (
    state.perInstance.has(id) ||
    (f.owner !== undefined && state.perInstanceMembers.has(f.start))
  )
    return true;
  return (
    f.copyOf !== undefined &&
    f.copyOf !== id &&
    perInstanceBody(tables, state, f.copyOf)
  );
}

export class InstancingState {
  concreteness: Concreteness;
  explicit = new Map<BodyId, Map<string, Type>>();
  instances = new Map<BodyId, Map<string, InstanceId>>();
  // By the method's first type parameter, which only its own list holds.
  sharedPlaceholders = new NodeMap<TypeParam, Map<string, Type>>();
  implicits = new Map<BodyId, Map<usize, Bound>>();
  // Which implicit parameters are references to their type, and how.
  lent = new Map<BodyId, Map<usize, RefType>>();
  definitions = new Map<BodyId, InstanceId>();
  // Generic functions whose definitions need types only an instance can compute, as `T[K]` with
  // `K extends keyof T` does, so each instance's body sees its concrete types themselves.
  perInstance = new Set<BodyId>();
  // The functions ownership inference considered, with their parameters as written, and what it
  // inferred, which a recheck compares with what the edited program infers.
  borrowCandidates: Candidate[] = [];
  inferredBorrows: string = "";
  // Generic bodies holding closures, as written, by their tree, and those a check started over on,
  // which each instance checks from a copy of its own.
  written = new Map<TreeId, Stmt[]>();
  startedOver = new Set<TreeId>();
  // Class members so checked, by where they are written, which every instance of a generic class
  // shares, so each instance's own body for the member sees its class's type arguments too.
  perInstanceMembers = new Set<usize>();
  // Instances still to check, drained via `pendingHead` so dequeue is O(1).
  pending: InstanceId[] = [];
  pendingHead: usize = 0;
  // Instance symbols already taken per body, avoiding O(K^2) scans when naming new instances.
  instanceSymbols = new Map<BodyId, Set<string>>();
  // What a call made inside an instance passed for each type parameter, where that was one of
  // the instance's own.
  sites = new NodeMap<Span & Id, Map<string, Type>>();
  // Each instance asked for, and the instance being checked when it was, 0 when none was: the
  // instances a program has are those its roots reach through these.
  requestFrom: usize[] = [];
  requestTo: usize[] = [];
  // Those only a pass thrown away asked for, never checked.
  abandoned = new Set<InstanceId>();
  // Why each instance a generic's call made exists, which an instantiation that never ends lists.
  causes = new Map<InstanceId, Cause>();

  constructor() {
    this.concreteness = new Concreteness();
  }
}

export class Instancing<H extends InstancingHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }
  all(): InstanceId[] {
    let out: InstanceId[] = [];
    for (const m of this.host.instancingState.instances.values())
      for (const i of m.values()) out.push(i);
    return out;
  }
  siteOf(at: Span & Id) {
    return this.host.instancingState.sites.get(at);
  }

  // The calls that asked for `id`, for an error only its type arguments cause: none for one with no
  // type arguments, its own or those of the instance a closure is written in.
  /** @throws {CompileError} */
  askedFor(this: Mut<this>, id: InstanceId): Note[] {
    let cur: InstanceId | undefined = id;
    let given = false;
    while (cur !== undefined && !given) {
      const instance = this.host.tables.arenas.instanceOf(cur!);
      if (!instance.concrete) return [];
      given = instance.bindings.size > 0;
      cur = bodyOf(this.host.tables.arenas, instance).closure?.parent;
    }
    return given ? instanceChain(this.host, id) : [];
  }

  // The type an arrow given as a generic body's argument is checked against: its parameter's
  // function type, with the type parameters the other arguments, or the written type
  // arguments, have decided. What it gives decides the rest, through \`infer\`.
  /** @throws {CompileError} */
  callbackType(
    this: Mut<this>,
    f: Ref<Body>,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: (Type | undefined)[],
    i: usize,
    at: Ref<Span>,
  ): CallbackType | undefined {
    const written =
      i < f.params.length && f.params[i]!.type !== undefined
        ? cloneTypeNode(f.params[i]!.type!)
        : undefined;
    const params = typeParamsOf(f);
    // A parameter written as a type parameter given a function type, by the call as in
    // `id<(x: i64) => i64>((x) => x * 2)` or by its class's instance, types the arrow as that function.
    if (written?.kind === "ref" && written.args.length === 0) {
      const k = params.findIndex((p) => p.name === written.name);
      const given =
        k < 0
          ? f.scope !== undefined
            ? f.scope.get(written.name)
            : undefined
          : typeArgs.length === params.length
            ? this.host.resolveType(cloneTypeNode(typeArgs[k as usize]!))
            : undefined;
      const r =
        given === undefined || typeof given === "string"
          ? undefined
          : this.host.tables.typing.rec(given);
      if (r?.kind === "dyn") {
        const callable = this.host.tables.typing.callableOf.get(r.of);
        return callable === undefined
          ? undefined
          : { type: callable, open: false };
      }
      if (r?.kind !== "function") return undefined;
      if (r.generic !== undefined)
        throw unsupported("unsupported.genericFunctionTypesTypeArguments", at);
      return { type: given as FunctionType, open: false };
    }
    if (written?.kind !== "function" || !this.generic(f.bodyId))
      return undefined;
    let bindings = new Map<string, Type>();
    if (typeArgs.length === params.length)
      for (let k: usize = 0; k < params.length; k++)
        bindings.set(
          params[k]!.name,
          this.host.resolveType(cloneTypeNode(typeArgs[k]!)),
        );
    else {
      const names = new Set(params.map((p) => p.name));
      for (let k: usize = 0; k < f.params.length && k < argTypes.length; k++) {
        const given = argTypes[k];
        if (f.params[k]!.type !== undefined && given !== undefined && k !== i)
          infer(
            this.host.tables,
            this.host.decls,
            f.params[k]!.type!,
            given,
            names,
            bindings,
            at,
          );
      }
    }
    // Inferred from a literal, a type parameter types the arrow as its base type unless its bound
    // refuses the widened type, as `K extends keyof M` does; written, as the instance has it, so a
    // callable the arrow is given fits the instance's own.
    const explicit = typeArgs.length === params.length;
    let scope = new Map<string, Type>();
    if (f.scope !== undefined) for (const [n, t] of f.scope) scope.set(n, t);
    for (const [n, t] of this.explicitPlaceholders(f.bodyId)) scope.set(n, t);
    for (const [n, t] of bindings) {
      scope.set(n, this.host.tables.typing.lowerKeepingBrands(t, true));
    }
    if (!explicit) {
      let undecidedNames = new Set<string>();
      for (const p of params)
        if (!bindings.has(p.name)) undecidedNames.add(p.name);
      for (const p of params) {
        if (!bindings.has(p.name)) continue;
        const lowered = scope.get(p.name)!;
        const widened = this.host.tables.typing.widenLet(lowered);
        if (p.constraint === undefined) {
          scope.set(p.name, widened);
          continue;
        }
        if (
          undecidedNames.size > 0 &&
          holdsNode(
            { of: "typeNode", node: p.constraint },
            (x) =>
              x.of === "typeNode" &&
              x.node.kind === "ref" &&
              undecidedNames.has(x.node.name),
          )
        ) {
          scope.set(p.name, widened);
          continue;
        }
        let bound: Type | undefined;
        try {
          bound = this.host.resolveIn(scope, p.constraint);
        } catch (e) {
          if (e instanceof CompileError && perInstance(e)) bound = undefined;
          else throw e;
        }
        if (
          bound === undefined ||
          perInstanceStandIn(this.host.tables.typing, bound)
        ) {
          scope.set(p.name, widened);
          continue;
        }
        const trait =
          typeof bound === "string"
            ? undefined
            : this.host.tables.typing.rec(bound);
        if (trait !== undefined && trait.kind === "interface") {
          scope.set(p.name, widened);
          continue;
        }
        if (this.host.tables.typing.fits(widened, bound)) {
          scope.set(p.name, widened);
          continue;
        }
        if (this.host.tables.typing.fits(lowered, bound)) {
          scope.set(p.name, lowered);
          continue;
        }
        const literal = literalArgument(
          this.host.tables.typing,
          f,
          p.name,
          args,
        );
        if (
          literal !== undefined &&
          this.host.tables.typing.fits(literal, bound)
        ) {
          scope.set(p.name, literal);
          continue;
        }
        const listed = literalElementsArgument(
          this.host.tables.typing,
          f,
          p.name,
          args,
        );
        if (
          listed !== undefined &&
          this.host.tables.typing.fits(listed, bound)
        ) {
          scope.set(p.name, listed);
          continue;
        }
        const caller = this.host.checking();
        const fielded =
          caller !== undefined
            ? literalFieldsArgument(
                this.host.tables.typing,
                f,
                p.name,
                args,
                lowered,
                bound,
                this.host.tables.arenas.instanceOf(caller).types,
              )
            : undefined;
        if (fielded !== undefined) {
          scope.set(p.name, fielded);
          continue;
        }
        let members = this.host.members();
        checkBound(lowered, bound, members, at);
      }
    }
    const resolved = this.host.resolveIn(scope, written);
    const t =
      typeof resolved === "string"
        ? undefined
        : this.host.tables.typing.rec(resolved);
    if (t?.kind !== "function") return undefined;
    // A parameter only the callback itself could decide is left for the call to report.
    const undecided = [...this.explicitPlaceholders(f.bodyId)]
      .filter(([n, p]) => scope.get(n) === p)
      .map(([, p]) => p);
    if (
      t.params.some((p) =>
        this.host.tables.typing.holdsPart(
          p,
          (u) => undecided.includes(u),
          true,
        ),
      )
    )
      return undefined;
    // What it gives is left open while it names a type parameter the call hasn't decided.
    const undecidedIn = (u: Type) =>
      this.host.tables.typing.holdsPart(
        u,
        (v) => {
          const r =
            typeof v === "string" ? undefined : this.host.tables.typing.rec(v);
          return r?.kind === "param" && r.concrete === undefined;
        },
        true,
      );
    const open = undecidedIn(t.returns);
    // So is what it throws, which the arrow then infers. A tentative `never` inferred from an
    // earlier non-throwing callback stays open for a later callback whose `throws` names that
    // type parameter, while parameter positions still see `never` rather than a placeholder.
    const thrown = t.throws ?? this.host.tables.typing.promiseThrows(t.returns);
    const tentativeNever =
      !explicit &&
      (thrown === undefined || thrown === "never") &&
      written.throws !== undefined &&
      holdsNode(
        { of: "typeNode", node: written.throws },
        (x) =>
          x.of === "typeNode" &&
          x.node.kind === "ref" &&
          bindings.get(x.node.name) === "never",
      );
    const openError =
      (thrown !== undefined && undecidedIn(thrown)) || tentativeNever;
    const returns = open
      ? "void"
      : openError &&
          this.host.tables.typing.promiseThrows(t.returns) !== undefined
        ? this.host.tables.typing.promiseInterface(
            this.host.tables.typing.promiseElement(t.returns)!,
          )
        : t.returns;
    const made = this.host.tables.typing.functionType(
      t.names.slice(),
      t.params,
      returns,
      openError ? undefined : t.throws,
      t.rest === true,
      t.construct === true,
    );
    if (openError) this.host.tables.typing.openThrows.add(made);
    if (open) this.host.tables.typing.openReturns.add(made);
    return { type: made, open };
  }

  // A generic class's constructor lent a value as `Mut<T>` keeps its read-only fields too.
  /** @throws {CompileError} */
  constructs(
    this: Mut<this>,
    f: Ref<Body>,
    args: Ref<Expr[]>,
    argTypes: Type[],
  ) {
    let scope = new Map<string, Type>();
    if (f.scope !== undefined) for (const [n, t] of f.scope) scope.set(n, t);
    const params = this.classParamsOf(f.bodyId);
    const name =
      f.owner !== undefined
        ? this.host.tables.typing.rec(f.owner).name
        : f.name;
    readOnlyKept(this.host, f.params, params, scope, argTypes, args, name);
  }

  // A body's written return type. A reference to the type a reference parameter borrows is
  // to what that parameter points at, which may be wider, so a caller reads it as it is.
  /** @throws {CompileError} */
  returnTypeOf(
    this: Mut<this>,
    f: Ref<Body>,
    scope: Map<string, Type>,
  ): Type | undefined {
    return this.writtenReturn(f, scope);
  }
  /** @throws {CompileError} */
  private writtenReturn(
    this: Mut<this>,
    f: Ref<Body>,
    scope: Map<string, Type>,
  ): Type | undefined {
    if (f.returnType === undefined) return undefined;
    // `x is T` is a boolean that tells a caller's condition what x is; `asserts x is T` and
    // `asserts c` give nothing, and tell the statements after a call.
    if (f.returnType.kind === "predicate") {
      const p = cloneTypeNode(f.returnType);
      if (p.kind !== "predicate") return undefined;
      // `this is T` tells a condition calling the method on a union of classes which member it
      // holds, so T names a member rather than fitting the declaring class.
      if (p.name === "this") {
        if (p.asserts || p.type === undefined)
          throw unsupported("unsupported.assertsThisTypePredicates", p);
        if (f.self === undefined || f.self.constructor)
          throw new CompileError(
            "E0114",
            "a 'this' type predicate is written on a method, which has a 'this'",
            p.start,
            p.end,
          );
        let self = new Map<string, Type>();
        for (const [n, t] of scope) self.set(n, t);
        self.set("this", f.self.type);
        this.host.resolveSigned(f.bodyId, self, p.type!);
        return "boolean";
      }
      const param = f.params.find(
        (x) => x.pattern.kind === "ident" && x.pattern.name === p.name,
      );
      if (param === undefined)
        throw catalogued(
          "E0114",
          "generics.predicateParam",
          [p.name],
          p.start,
          p.end,
        );
      if (p.asserts && (f.async === true || f.generator === true))
        throw new CompileError(
          "E0101",
          "an assertion function can't be async or a generator, since its caller must know it returned; return normally or throw",
          p.start,
          p.end,
        );
      if (p.asserts && param.comptime)
        throw new CompileError(
          "E0101",
          `an assertion can't name a comptime parameter, since its value is known while compiling, and '${p.name}' is one`,
          p.start,
          p.end,
        );
      const narrowed =
        p.type !== undefined
          ? this.host.resolveSigned(f.bodyId, scope, p.type)
          : undefined;
      const declared =
        param.type !== undefined
          ? this.host.resolveSigned(f.bodyId, scope, param.type)
          : undefined;
      // Fish has no truthiness, so `asserts c` asserts a boolean is true.
      if (p.asserts && p.type === undefined) {
        if (declared !== "boolean")
          throw new CompileError(
            "E0101",
            `'asserts ${p.name}' needs '${p.name}' to be a 'boolean', as a condition is; write 'asserts ${p.name} is T' to say what type it holds`,
            p.start,
            p.end,
          );
        return "void";
      }
      // A predicate on a borrowed parameter says what the value it points to is.
      const ref =
        declared !== undefined && typeof declared !== "string"
          ? this.host.tables.typing.rec(declared)
          : undefined;
      const held = ref?.kind === "ref" ? ref.to : declared;
      if (
        narrowed !== undefined &&
        held !== undefined &&
        !this.host.tables.typing.fits(narrowed, held)
      )
        throw catalogued(
          "E0101",
          "generics.predicateType",
          [
            this.host.tables.typing.show(narrowed),
            this.host.tables.typing.show(held),
          ],
          p.type!.start,
          p.type!.end,
        );
      return p.asserts ? "void" : "boolean";
    }
    // A function type returned is a stored callable, and a `Promise<T>` a boxed future, except
    // as an async function's own result, which its `Promise<T>` describes.
    // In a method's return type, `this` is the class of the receiver: each subclass checks its own copy.
    let self = new Map<string, Type>();
    for (const [n, t] of scope) self.set(n, t);
    if (f.self !== undefined && !f.self.constructor)
      self.set("this", f.self.type);
    const written = this.host.resolveSigned(f.bodyId, self, f.returnType);
    const returned =
      f.async === true ? written : this.host.tables.typing.stored(written);
    if (typeof returned === "string") return returned;
    const t = this.host.tables.typing.rec(returned);
    if (t.kind !== "ref") return returned;
    // Only the one parameter the result borrows from, by its lifetime or by elision.
    const implicit = this.implicitOf(f.bodyId);
    const life = t.life;
    let refs: usize[] = [];
    let index: usize = 0;
    for (const p of f.params) {
      const i = index;
      index++;
      const lent = this.host.instancingState.lent.get(f.bodyId);
      const kept = lent !== undefined ? lent.get(i) : undefined;
      const type =
        kept !== undefined
          ? kept
          : p.type !== undefined
            ? this.host.resolveSigned(f.bodyId, scope, p.type)
            : undefined;
      const r =
        type !== undefined && typeof type !== "string"
          ? this.host.tables.typing.rec(type)
          : undefined;
      if (
        r !== undefined &&
        r.kind === "ref" &&
        (life === undefined || r.life === life)
      )
        refs.push(i);
    }
    const i = refs.length === 1 ? refs[0]! : undefined;
    const method = f.self !== undefined && !f.self.constructor;
    const bound =
      i !== undefined && !(method && life === undefined)
        ? implicit.get(i)
        : undefined;
    if (i === undefined || bound === undefined) return returned;
    const lent = this.host.instancingState.lent.get(f.bodyId);
    if (
      lent === undefined ||
      !lent.has(i) ||
      this.host.tables.typing.lower(t.to) !==
        this.host.tables.typing.lower(bound)
    )
      return returned;
    const given = scope.get(`#${i}`);
    return this.host.tables.typing.refType(
      given !== undefined ? given : bound,
      t.mutable,
      life,
    );
  }

  // A body's parameter types as written: an implicit parameter's is its interface or object
  // type, which is what an interface's method signature is compared with.
  /** @throws {CompileError} */
  declaredParams(this: Mut<this>, f: Ref<Body>): Type[] {
    const implicit = this.implicitOf(f.bodyId);
    let scope = new Map<string, Type>();
    if (f.scope !== undefined) for (const [n, t] of f.scope) scope.set(n, t);
    let out: Type[] = [];
    for (let i: usize = 0; i < f.params.length; i++) {
      const implicitType = this.implicitParam(f.bodyId, i, implicit.get(i));
      out.push(
        implicitType !== undefined
          ? implicitType
          : this.host.paramTypeIn(f.bodyId, scope, i),
      );
    }
    return out;
  }

  // An implicit parameter's type as the body and its callers see it: borrowed when it is a
  // reference, and empty when it is optional and left out.
  private implicitParam(
    this: Mut<this>,
    id: BodyId,
    i: usize,
    t: Type | undefined,
  ): Type | undefined {
    const optional = this.host.tables.arenas.bodyOf(id).params[i]!.optional;
    return t !== undefined && optional
      ? this.host.tables.typing.unionType([t, "null"])
      : this.lentAs(id, i, t);
  }

  // An implicit parameter's type, borrowed when the parameter is a reference to it.
  private lentAs(
    this: Mut<this>,
    id: BodyId,
    i: usize,
    t: Type | undefined,
  ): Type | undefined {
    const lent = this.host.instancingState.lent.get(id);
    const ref = lent !== undefined ? lent.get(i) : undefined;
    if (t === undefined || ref === undefined) return t;
    const r = this.host.tables.typing.rec(ref);
    return this.host.tables.typing.refType(t, r.mutable, r.life);
  }

  // A generic body is checked once at its definition, with placeholders for its type
  // parameters, whether or not anything instantiates it.
  // It is made once per body: fresh placeholders would make a new instance each time.
  /** @throws {CompileError} */
  definition(this: Mut<this>, f: Ref<Body>): Ref<Instance> {
    if (!this.generic(f.bodyId)) return this.instanceOf(f);
    const known = this.host.instancingState.definitions.get(f.bodyId);
    if (known !== undefined) return this.host.tables.arenas.instanceOf(known);
    let scope = this.explicitPlaceholders(f.bodyId);
    for (const [i, bound] of this.implicitOf(f.bodyId)) {
      const shown = this.host.tables.typing.show(bound);
      const same = this.sameParams(
        f.bodyId,
        i,
        bound,
        merged(scopeCopy(f), scope),
      );
      scope.set(`#${i}`, this.host.tables.typing.typeParameter(shown, same));
    }
    // A comptime parameter's value is known only at each call; the definition has a placeholder.
    for (const p of f.params)
      if (p.comptime)
        scope.set(
          comptimeName(p),
          this.host.tables.typing.typeParameter(comptimeName(p), undefined),
        );
    const found = this.instanceOf(f, merged(scopeCopy(f), scope));
    const id = found.id;
    this.host.instancingState.definitions.set(f.bodyId, id);
    return this.host.tables.arenas.instanceOf(id);
  }

  // A member of a generic class's instance runs with the class's type arguments in scope.
  /** @throws {CompileError} */
  instanceOf(
    this: Mut<this>,
    f: Ref<Body>,
    given?: Map<string, Type>,
  ): Ref<Instance> {
    const bindings = given !== undefined ? given : scopeCopy(f);
    let parts: string[] = [];
    for (const t of bindings.values())
      parts.push(this.host.tables.typing.keyId(t));
    const key = parts.join(",");
    if (!this.host.instancingState.instances.has(f.bodyId))
      this.host.instancingState.instances.set(
        f.bodyId,
        new Map<string, InstanceId>(),
      );
    let byKey = this.host.instancingState.instances.get(f.bodyId)!;
    const known = byKey.get(key);
    const asking = this.host.asker();
    if (known !== undefined) {
      this.host.instancingState.requestFrom.push(asking);
      this.host.instancingState.requestTo.push(known as usize);
      if (this.host.instancingState.abandoned.delete(known))
        this.host.instancingState.pending.push(known);
      if (
        this.host.tables.session.reachableOnly === true &&
        this.host.tables.arenas.instanceOf(known).concrete &&
        f.owner !== undefined
      )
        this.host.reachClass(f.bodyId);
      return this.host.tables.arenas.instanceOf(known);
    }
    // Every type parameter, implicit ones included, needs a concrete binding to compile.
    const complete =
      typeParamsOf(f).every((p) => bindings.has(p.name)) &&
      [...this.implicitOf(f.bodyId).keys()].every((i) =>
        bindings.has(`#${i}`),
      ) &&
      f.params.every((p) => !p.comptime || bindings.has(comptimeName(p)));
    const isConcrete =
      complete &&
      [...bindings].every(
        ([name, t]) =>
          isApart(name) ||
          this.host.instancingState.concreteness.concrete(
            this.host.tables.typing,
            t,
          ),
      );
    const generic = bindings.size > 0;
    // The arena's own body, by its id: `f` may be a copy taken before an earlier check rebuilt it.
    const body = f.bodyId;
    if (!this.host.instancingState.instanceSymbols.has(body))
      this.host.instancingState.instanceSymbols.set(body, new Set<string>());
    let symbols = this.host.instancingState.instanceSymbols.get(body)!;
    const symbol =
      generic && isConcrete
        ? instanceSymbol(this.host, f.name, bindings, symbols)
        : f.name;
    if (!(generic && isConcrete)) symbols.add(symbol);
    this.host.instancingState.instanceSymbols.set(body, symbols);
    const checking = this.host.checking();
    const depth =
      generic && checking !== undefined
        ? this.host.tables.arenas.instanceOf(checking).depth + 1
        : 0;
    const found = this.host.tables.arenas.addInstance({
      body,
      symbol,
      bindings,
      concrete: isConcrete,
      depth,
      returns: "void",
      ...emptyTables(this.host.tables.session.plain === true),
    });
    const foundId = found.id;
    byKey.set(key, foundId);
    this.host.instancingState.instances.set(f.bodyId, byKey);
    this.host.instancingState.pending.push(foundId);
    this.host.instancingState.requestFrom.push(asking);
    this.host.instancingState.requestTo.push(foundId as usize);
    if (
      this.host.tables.session.reachableOnly === true &&
      isConcrete &&
      f.owner !== undefined
    )
      this.host.reachClass(body);
    return this.host.tables.arenas.instanceOf(foundId);
  }

  // The instance of a static `from` that wraps a raised error of type `error`, and the type it takes
  // the error as: the error's own where the parameter is an implicit type parameter, as in a call.
  // Undefined for an async function where one giving nothing is wanted, which only a call boxes.
  /** @throws {CompileError} */
  wrapping(
    this: Mut<this>,
    from: BodyId,
    error: Type,
    at: Ref<Span>,
  ): { param: Type; via: InstanceId } | undefined {
    const f = cloneSignature(this.host.tables.arenas.bodyOf(from));
    let bindings = scopeCopy(f);
    const bound = this.implicitOf(from).get(0);
    if (bound !== undefined) {
      const own = this.host.tables.typing.unfold(error);
      if (startedAtCalls(this.host.tables.typing, own, bound) !== own)
        return undefined;
      // One leaving out an optional field is copied into the parameter's type, as an argument is.
      const missing = lacks(this.host.tables.typing, own, bound);
      const stands = missing !== undefined && missing !== "" ? bound : own;
      bindings.set(
        "#0",
        this.host.instancingState.concreteness.concrete(
          this.host.tables.typing,
          stands,
        )
          ? stands
          : this.host.tables.typing.concreteKeepingSpelling(stands),
      );
    }
    const via = this.instanceOf(f, bindings).id;
    this.ends(f, via, at);
    return { param: this.paramTypes(via)[0]!, via };
  }

  // The instance a call runs: a generic function's type arguments come from the call, or are
  // inferred from its arguments, and must satisfy their bounds.
  /** @throws {CompileError} */
  instantiate(
    this: Mut<this>,
    f: Ref<Body>,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: Type[],
    at: Ref<Span & Id>,
    newTarget?: ClassType,
  ): Ref<Instance> {
    // A call of a body whose signature failed, or whose result only its body could tell, would
    // report the same mistake again in other words; one with a written signature is typed by it.
    const failed = this.host.failure(f);
    // The statements are read from the arena, since `f` may be a copy of the signature alone.
    const signature = {
      start: f.start,
      end: firstStatementAt(this.host.tables.arenas, f),
    };
    if (
      failed !== undefined &&
      (f.returnType === undefined ||
        (failed.start >= signature.start && failed.end <= signature.end))
    )
      throw failed;
    const params = typeParamsOf(f);
    const least = params.filter((p) => p.default === undefined).length;
    if (
      typeArgs.length > 0 &&
      (typeArgs.length < least || typeArgs.length > params.length)
    ) {
      const expected =
        least === params.length ? `${least}` : `${least}-${params.length}`;
      throw catalogued(
        "E0106",
        expected === "1" ? "expr.expectedOneTypeArg" : "expr.expectedTypeArgs",
        [expected, `${typeArgs.length}`],
        at.start,
        at.end,
      );
    }
    if (!this.generic(f.bodyId)) {
      if (newTarget !== undefined) {
        let given = scopeCopy(f);
        given.set(NEW_TARGET, newTarget);
        return this.instanceOf(f, given);
      }
      return this.instanceOf(f);
    }
    // Optional parameters may be left out at the end.
    const required = f.params.filter((p) => !p.optional).length;
    if (args.length < required || args.length > f.params.length) {
      const expected =
        required === f.params.length
          ? `${required}`
          : `${required}-${f.params.length}`;
      throw catalogued(
        "E0501",
        expected === "1" ? "expr.expectedOneArg" : "expr.expectedArgs",
        [expected, `${args.length}`],
        at.start,
        at.end,
      );
    }
    let bindings = new Map<string, Type>();
    if (typeArgs.length > 0) {
      for (let i: usize = 0; i < typeArgs.length; i++) {
        const resolved = this.host.resolveType(cloneTypeNode(typeArgs[i]!));
        bindings.set(
          params[i]!.name,
          this.host.tables.typing.heldArgument(resolved),
        );
      }
    } else {
      const names = new Set(params.map((p) => p.name));
      for (let i: usize = 0; i < f.params.length && i < argTypes.length; i++) {
        if (f.params[i]!.type === undefined) continue;
        const given = this.iteratesAs(f.params[i]!.type!, argTypes[i]!, {
          start: at.start,
          end: at.end,
        });
        infer(
          this.host.tables,
          this.host.decls,
          f.params[i]!.type!,
          given,
          names,
          bindings,
          at,
        );
      }
      // `G extends Generator<U>` decides `U` from what `G`'s generator yields.
      for (const p of params) {
        const yields = bindings.has(p.name)
          ? this.host.tables.typing.yieldsOf(bindings.get(p.name)!)
          : undefined;
        if (
          p.constraint !== undefined &&
          p.constraint.kind === "ref" &&
          p.constraint.name === "Generator" &&
          p.constraint.args.length === 1 &&
          yields !== undefined
        )
          infer(
            this.host.tables,
            this.host.decls,
            p.constraint.args[0]!,
            yields,
            names,
            bindings,
            at,
          );
      }
    }
    // FinalizationRegistry.register and .unregister require Rc targets and unregister tokens;
    // report a dedicated error rather than a generic inference failure when given a non-Rc value.
    if (f.start >= STD_BASE && f.owner !== undefined) {
      const ownerRec = this.host.tables.typing.rec(f.owner);
      if (
        ownerRec.kind === "class" &&
        ownerRec.generic?.name === "FinalizationRegistry"
      ) {
        if (f.name.endsWith(".register")) {
          if (
            argTypes.length >= 1 &&
            !isRcType(this.host.tables.typing, argTypes[0]!)
          )
            throw catalogued(
              "E0107",
              "generics.finalizationTarget",
              [
                this.host.tables.typing.show(
                  unwrappedRc(this.host.tables.typing, argTypes[0]!),
                ),
              ],
              at.start,
              at.end,
            );
          if (
            argTypes.length >= 3 &&
            argTypes[2]! !== "null" &&
            !isRcType(this.host.tables.typing, argTypes[2]!)
          )
            throw catalogued(
              "E0107",
              "generics.finalizationToken",
              [
                this.host.tables.typing.show(
                  unwrappedRc(this.host.tables.typing, argTypes[2]!),
                ),
              ],
              at.start,
              at.end,
            );
        } else if (
          f.name.endsWith(".unregister") &&
          argTypes.length >= 1 &&
          !isRcType(this.host.tables.typing, argTypes[0]!)
        ) {
          throw catalogued(
            "E0107",
            "generics.finalizationToken",
            [
              this.host.tables.typing.show(
                unwrappedRc(this.host.tables.typing, argTypes[0]!),
              ),
            ],
            at.start,
            at.end,
          );
        }
      }
    }
    // A parameter neither written nor inferred takes its default, seeing those before it.
    for (const p of params) {
      if (bindings.has(p.name) || p.default === undefined) continue;
      let seen = new Map<string, Type>();
      if (f.scope !== undefined) for (const [n, t] of f.scope) seen.set(n, t);
      for (const [n, t] of bindings) seen.set(n, t);
      const d = this.host.resolveIn(seen, p.default);
      bindings.set(p.name, this.host.tables.typing.heldArgument(d));
    }
    if (typeArgs.length === 0 && params.some((p) => !bindings.has(p.name))) {
      let names = new Set(params.map((p) => p.name));
      names.add(COVERED);
      let again = new Map<string, Type>();
      try {
        for (
          let i: usize = 0;
          i < f.params.length && i < argTypes.length;
          i++
        ) {
          if (f.params[i]!.type === undefined) continue;
          const given = this.iteratesAs(f.params[i]!.type!, argTypes[i]!, {
            start: at.start,
            end: at.end,
          });
          infer(
            this.host.tables,
            this.host.decls,
            f.params[i]!.type!,
            given,
            names,
            again,
            at,
          );
        }
        for (const p of params)
          if (!bindings.has(p.name) && again.has(p.name))
            bindings.set(p.name, again.get(p.name)!);
      } catch (e) {
        // A second inference that conflicts leaves the parameter undecided, refused below.
        if (!(e instanceof CompileError)) throw e;
      }
    }
    for (const p of params) {
      const type = bindings.get(p.name);
      if (type === undefined)
        throw catalogued(
          "E0104",
          "generics.cantInfer",
          [p.name],
          at.start,
          at.end,
        );
      const r =
        typeof type === "string"
          ? undefined
          : this.host.tables.typing.rec(type);
      if (r?.kind === "interface") {
        throw catalogued(
          "E0115",
          "generics.interfaceArgument",
          [],
          at.start,
          at.end,
        );
      }
      if (r !== undefined && r.kind === "function" && r.generic !== undefined)
        throw unsupported("unsupported.genericFunctionTypesTypeArguments", at);
      // A closure inferred for T is the closure's own type, compiled for it, unless the body holds
      // T in a type argument, which holds the boxed callable, as a written function type is.
      if (
        (r?.kind === "closure" || r?.kind === "function") &&
        heldInArgument(this.host.tables.arenas, f, p.name)
      )
        bindings.set(p.name, this.host.tables.typing.heldArgument(type));
    }
    // A bound may name the class's parameters too, as this instance of it holds them.
    let bounded = new Map<string, Type>();
    if (f.scope !== undefined) for (const [n, t] of f.scope) bounded.set(n, t);
    for (const [n, t] of bindings) bounded.set(n, t);
    for (const p of params) {
      if (p.constraint === undefined) continue;
      const bound = this.host.resolveIn(bounded, p.constraint);
      // A number literal argument is that literal where the bound takes it and not its type, as
      // `lt(1)` with `K extends 1 | 2` infers `1` in TypeScript.
      const literal =
        typeArgs.length === 0 &&
        !this.host.tables.typing.fits(bindings.get(p.name)!, bound)
          ? literalArgument(this.host.tables.typing, f, p.name, args)
          : undefined;
      if (literal !== undefined && this.host.tables.typing.fits(literal, bound))
        bindings.set(p.name, literal);
      // So does an array of literals, which is named by its literals when the bound refuses them.
      const listed =
        typeArgs.length === 0 &&
        !this.host.tables.typing.fits(bindings.get(p.name)!, bound)
          ? literalElementsArgument(this.host.tables.typing, f, p.name, args)
          : undefined;
      if (listed !== undefined) bindings.set(p.name, listed);
      const caller = this.host.checking();
      const fielded =
        typeArgs.length === 0 &&
        caller !== undefined &&
        !this.host.tables.typing.fits(bindings.get(p.name)!, bound)
          ? literalFieldsArgument(
              this.host.tables.typing,
              f,
              p.name,
              args,
              bindings.get(p.name)!,
              bound,
              this.host.tables.arenas.instanceOf(caller).types,
            )
          : undefined;
      if (fielded !== undefined) bindings.set(p.name, fielded);
      bounded.set(p.name, bindings.get(p.name)!);
      let members = this.host.members();
      checkBound(bindings.get(p.name)!, bound, members, at);
      checkPlainData(this.host.tables, p.constraint, bindings.get(p.name)!, at);
    }
    // A type parameter only an arrow's own parameters decided is still the definition's
    // placeholder, which the arrow was typed with; a body calling itself passes its placeholder
    // on in an argument of its own.
    const open = new TypeSet([...this.explicitPlaceholders(f.bodyId).values()]);
    // A placeholder an argument holds, directly or in a function-typed parameter's bound.
    if (typeArgs.length === 0)
      for (const p of params) {
        const t = bindings.get(p.name)!;
        if (!open.has(t)) continue;
        let held = false;
        for (let i: usize = 0; i < args.length && i < argTypes.length; i++)
          if (
            !held &&
            args[i]!.kind !== "arrow" &&
            holdsPlaceholder(this.host.tables.typing, argTypes[i]!, t)
          )
            held = true;
        if (!held)
          throw catalogued(
            "E0104",
            "generics.cantInfer",
            [p.name],
            at.start,
            at.end,
          );
      }
    readOnlyKept(this.host, f.params, params, bindings, argTypes, args, f.name);
    // An argument from inside another instance may be one of its type parameters; the instance
    // is keyed by what that stands for, and the call site remembers the parameter itself.
    let own = new Map<string, Type>();
    for (const p of params) own.set(p.name, bindings.get(p.name)!);
    // A `Generator<T>` or `Promise<T>` bound names the function's own type parameters, which the
    // call has just decided, so the argument is checked against what they stand for.
    // So does a function type's, and the class's own parameters stand for what this class
    // instance gives them.
    const classParams = this.classParamsOf(f.bodyId);
    const outer = classPlaceholders(this.host, classParams);
    let decided = new TypeMap<Type, Type>();
    for (const [name, held] of this.explicitPlaceholders(f.bodyId)) {
      const given = bindings.get(name);
      if (given !== undefined) decided.set(held, given);
    }
    for (const [name, held] of outer) {
      const given = f.scope !== undefined ? f.scope.get(name) : undefined;
      if (given !== undefined) decided.set(held, given);
    }
    for (const [i, bound] of this.implicitOf(f.bodyId)) {
      const meant = rebound(this.host, bound, decided);
      if (f.params[i]!.optional) {
        own.set(
          `#${i}`,
          presentArgument(
            this.host,
            i < args.length ? args[i] : undefined,
            i < argTypes.length ? argTypes[i] : undefined,
            meant,
          ),
        );
        continue;
      }
      const lentAs = this.host.instancingState.lent.get(f.bodyId)!.get(i);
      const stands = implicitArgument(
        this.host,
        args[i]!,
        argTypes[i]!,
        meant,
        lentAs,
        inferredRef(f.params[i]!),
      );
      own.set(`#${i}`, startedAtCalls(this.host.tables.typing, stands, meant));
      const given = argTypes[i]!;
      const r =
        typeof given === "string"
          ? undefined
          : this.host.tables.typing.rec(given);
      const held = r?.kind === "ref" ? r.to : given;
      const ref = this.host.instancingState.lent.get(f.bodyId)!.get(i);
      const unlocked =
        ref !== undefined && this.host.tables.typing.rec(ref).mutable
          ? this.host.tables.typing.unlocks(held, meant)
          : undefined;
      if (unlocked !== undefined)
        throw catalogued(
          "E0206",
          "generics.readOnlyLent",
          [unlocked, f.name, this.host.tables.typing.show(meant)],
          args[i]!.start,
          args[i]!.end,
        );
      if (
        r !== undefined &&
        r.kind === "closure" &&
        r.once !== undefined &&
        r.once !== "" &&
        repeats(this.host.tables.arenas.treeOf(f.tree), paramName(f.params[i]!))
      ) {
        throw catalogued(
          "E0210",
          "generics.calledOnce",
          [f.name, paramName(f.params[i]!), r.once],
          args[i]!.start,
          args[i]!.end,
        );
      }
    }
    // Each value a comptime parameter is given makes an instance of its own.
    for (let i: usize = 0; i < f.params.length; i++)
      if (f.params[i]!.comptime)
        own.set(
          comptimeName(f.params[i]!),
          this.host.comptimeArgument(args[i]!),
        );
    // A type argument holding a pattern keeps it, so the instance's parameters still ask for it,
    // but not a type parameter of the caller's, as nothing checks an instance made with one. One
    // holding no type parameter keeps how its fields were spelled, which printing and JSON read.
    let lowered = new Map<string, Type>();
    for (const [name, t] of own)
      lowered.set(
        name,
        this.host.instancingState.concreteness.concrete(
          this.host.tables.typing,
          t,
        )
          ? t
          : this.host.tables.typing.concreteKeepingSpelling(t),
      );
    // Every instance of the calling body shares the call's node, so each call resets it.
    if ([...own].some(([name, t]) => lowered.get(name) !== t))
      this.host.instancingState.sites.set(
        { id: at.id, start: at.start, end: at.end },
        own,
      );
    else this.host.instancingState.sites.delete(at);
    if (newTarget !== undefined) lowered.set(NEW_TARGET, newTarget);
    const id = this.instanceOf(f, merged(scopeCopy(f), lowered)).id;
    this.ends(f, id, at);
    return this.host.tables.arenas.instanceOf(id);
  }

  // Notes what asked for an instance, and refuses one that instances of itself led to without end.
  /** @throws {CompileError} */
  private ends(
    this: Mut<this>,
    f: Ref<Body>,
    id: InstanceId,
    at: Ref<Span>,
  ): void {
    const checking = this.host.checking();
    if (
      checking !== undefined &&
      this.host.tables.arenas.instanceOf(id).depth > 0 &&
      !this.host.instancingState.causes.has(id)
    )
      this.host.instancingState.causes.set(id, {
        from: checking!,
        start: at.start,
        end: at.end,
      });
    if (
      this.host.tables.arenas.instanceOf(id).depth > 64 ||
      wrapsForever(this.host, id)
    ) {
      const comptime = f.params.some((p) => p.comptime);
      const why =
        comptime &&
        typeParamsOf(f).length === 0 &&
        this.implicitOf(f.bodyId).size === 0
          ? "generics.neverEndsComptime"
          : comptime
            ? "generics.neverEndsComptimeOrLarger"
            : "generics.neverEnds";
      let error = catalogued("E0113", why, [f.name], at.start, at.end);
      error.notes = error.notes.concat(instanceChain(this.host, id));
      throw error;
    }
  }

  // The parameter types an instance's callers pass, or with `scopeOf(instance)`, the ones its
  // body sees.
  /** @throws {CompileError} */
  paramTypes(
    this: Mut<this>,
    id: InstanceId,
    given?: Map<string, Type>,
  ): Type[] {
    const instance = this.host.tables.arenas.instanceOf(id);
    const scope =
      given !== undefined ? given : merged(instance.bindings, undefined);
    const f = cloneSignature(bodyOf(this.host.tables.arenas, instance));
    const implicit = this.implicitOf(f.bodyId);
    // A generic class's instance gives its parameters what they stand for there, in an implicit
    // parameter's bound too, as a call decides the function's own.
    const classParams = this.classParamsOf(f.bodyId);
    const outer = classPlaceholders(this.host, classParams);
    let decided = new TypeMap<Type, Type>();
    for (const [name, held] of outer) {
      const given = scope.get(name);
      if (given !== undefined && given !== held) decided.set(held, given);
    }
    for (const [name, held] of this.explicitPlaceholders(f.bodyId)) {
      const given = scope.get(name);
      if (given !== undefined && given !== held) decided.set(held, given);
    }
    let out: Type[] = [];
    for (let i: usize = 0; i < f.params.length; i++) {
      const given = scope.get(`#${i}`);
      const bound =
        given !== undefined
          ? given
          : implicit.has(i)
            ? rebound(this.host, implicit.get(i)!, decided)
            : undefined;
      const implicitType = this.implicitParam(f.bodyId, i, bound);
      out.push(
        implicitType !== undefined
          ? implicitType
          : this.host.paramTypeIn(f.bodyId, scope, i),
      );
    }
    return out;
  }

  // What a concrete instance's body sees: each of its type parameters, and those of a generic
  // class it belongs to, offering only its bound, as at the definition, while holding the
  // concrete type for codegen. A function checked only per instance sees the concrete types.
  /** @throws {CompileError} */
  scopeOf(this: Mut<this>, id: InstanceId): Map<string, Type> {
    const f = cloneSignature(
      bodyOf(this.host.tables.arenas, this.host.tables.arenas.instanceOf(id)),
    );
    // What the instance's type parameters stand for, copied, as checking may add instances.
    const bindings = merged(
      this.host.tables.arenas.instanceOf(id).bindings,
      undefined,
    );
    const outer = this.host.classParams(f);
    const outerCount = outer.length;
    // A member checked only per instance sees its class's type arguments themselves, as this
    // instance of the class holds them.
    if (
      outerCount > 0 &&
      perInstanceBody(this.host.tables, this.host.instancingState, f.bodyId)
    ) {
      let held = merged(bindings, undefined);
      if (f.scope !== undefined)
        for (const [n, t] of f.scope) if (!held.has(n)) held.set(n, t);
      if (
        this.known(
          held,
          outer.map((p) => p.name),
        )
      )
        return held;
    }
    let scope = new Map<string, Type>();
    if (
      outer.length > 0 &&
      this.known(
        bindings,
        outer.map((p) => p.name),
      )
    )
      scope = placeholders(
        this.host,
        outer,
        undefined,
        merged(bindings, undefined),
        true,
      );
    else if (f.scope !== undefined)
      for (const [n, t] of f.scope) scope.set(n, t);
    // A constructor taking its base's parameters also holds the base's type arguments.
    if (f.scope !== undefined)
      for (const [name, t] of f.scope) if (!scope.has(name)) scope.set(name, t);
    const names = [
      ...typeParamsOf(f).map((p) => p.name),
      ...[...this.implicitOf(f.bodyId).keys()].map((i) => `#${i}`),
    ];
    // An implicit parameter of a class's member is seen in terms of the class's and method's
    // parameters as this body holds them, even while some parameters are still open.
    if (!this.known(bindings, names)) {
      if (outerCount === 0) return merged(bindings, undefined);
      // A generic method's own parameters are open here too, offering their bounds.
      for (const [name, t] of this.explicitPlaceholders(f.bodyId))
        if (!scope.has(name)) scope.set(name, bindings.get(name) ?? t);
      for (const [i, bound] of this.implicitOf(f.bodyId)) {
        if (
          this.host.tables.typing.kindOf(bound) !== "function" &&
          this.host.tables.typing.promiseElement(bound) === undefined
        )
          continue;
        if (!bindings.has(`#${i}`)) continue;
        const shown = this.host.tables.typing.show(bound);
        const same = this.sameParams(
          f.bodyId,
          i,
          bound,
          merged(scope, undefined),
        );
        scope.set(
          `#${i}`,
          this.host.tables.typing.wrapped(shown, same, bindings.get(`#${i}`)!),
        );
      }
      return scope;
    }
    if (perInstanceBody(this.host.tables, this.host.instancingState, f.bodyId))
      return bindings;
    for (const [name, t] of placeholders(
      this.host,
      typeParamsOf(f),
      merged(scope, undefined),
      merged(bindings, undefined),
    ))
      scope.set(name, t);
    for (const [i, bound] of this.implicitOf(f.bodyId)) {
      const shown = this.host.tables.typing.show(bound);
      const same = this.sameParams(
        f.bodyId,
        i,
        bound,
        merged(scope, undefined),
      );
      scope.set(
        `#${i}`,
        this.host.tables.typing.wrapped(shown, same, bindings.get(`#${i}`)!),
      );
    }
    return scope;
  }

  // Whether an instance gives each of `names` a concrete type.
  private known(
    this: Mut<this>,
    bindings: Ref<Map<string, Type>>,
    names: string[],
  ): boolean {
    for (const n of names) {
      const t = bindings.get(n);
      if (
        t === undefined ||
        !this.host.instancingState.concreteness.concrete(
          this.host.tables.typing,
          t,
        )
      )
        return false;
    }
    return true;
  }

  // A generic class's type parameters, for the body of one of its members.
  /** @throws {CompileError} */
  private classParamsOf(this: Mut<this>, id: BodyId): TypeParam[] {
    const f = cloneSignature(this.host.tables.arenas.bodyOf(id));
    let out: TypeParam[] = [];
    for (const p of this.host.classParams(f)) out.push(cloneTypeParam(p));
    return out;
  }

  // A function-typed parameter's bound as the body sees it: written in terms of the type
  // parameters the body itself holds, so calling it with one of them fits.
  /** @throws {CompileError} */
  private sameParams(
    this: Mut<this>,
    id: BodyId,
    i: usize,
    bound: Bound,
    scope: Map<string, Type>,
  ): Bound {
    const f = cloneSignature(this.host.tables.arenas.bodyOf(id));
    const t = this.host.resolveSigned(id, scope, f.params[i]!.type!);
    const r =
      typeof t === "string" ? undefined : this.host.tables.typing.rec(t);
    const own = r?.kind === "ref" ? r.to : t;
    return typeof own !== "string" &&
      this.host.tables.typing.kindOf(own) ===
        this.host.tables.typing.kindOf(bound)
      ? (own as Bound)
      : bound;
  }

  /** @throws {CompileError} */
  generic(this: Mut<this>, id: BodyId): boolean {
    const f = this.host.tables.arenas.bodyOf(id);
    const own =
      f.typeParams !== undefined && f.typeParams.some((p) => !isLifetime(p));
    const comptime = f.params.some((p) => p.comptime);
    if (own) return true;
    if (this.implicitOf(id).size > 0) return true;
    return comptime;
  }

  // One set of placeholders per body, so a parameter's type and the body name the same `T`;
  // callers get a copy they may add to.
  /** @throws {CompileError} */
  private explicitPlaceholders(this: Mut<this>, id: BodyId): Map<string, Type> {
    // An instance's own copy of a function has its original's parameters.
    const arenas: Ref<Arenas> = this.host.tables.arenas;
    const original = arenas.bodyOf(id).copyOf;
    if (
      original !== undefined &&
      (arenas.bodyOf(original).id === arenas.bodyOf(id).id ||
        perInstanceBody(this.host.tables, this.host.instancingState, original))
    )
      return this.explicitPlaceholders(original);
    let made = this.host.instancingState.explicit.get(id);
    if (made === undefined) {
      const f = cloneSignature(this.host.tables.arenas.bodyOf(id));
      // A generic method's own parameters are one placeholder for every instance of its class
      // when no bound names the class's parameters, so 'map<U>(): Box<U>' makes one 'Box<U>'.
      const own = typeParamsOf(f);
      const outer = this.host.classParams(f).map((p) => p.name);
      const shared =
        f.owner !== undefined &&
        own.length > 0 &&
        !own.some(
          (p) =>
            p.constraint !== undefined &&
            holdsNode(
              { of: "typeNode", node: p.constraint },
              (n) =>
                n.of === "typeNode" &&
                n.node.kind === "ref" &&
                outer.includes(n.node.name),
            ),
        );
      made = shared
        ? this.host.instancingState.sharedPlaceholders.get(f.typeParams![0]!)
        : undefined;
      // A bound may name the class's own parameters, as this instance holds them.
      const around = scopeCopy(f);
      if (made === undefined)
        made = placeholders(this.host, own, around, undefined);
      if (shared)
        this.host.instancingState.sharedPlaceholders.set(
          cloneTypeParam(f.typeParams![0]!),
          merged(made, undefined),
        );
      const copy = merged(made, undefined);
      this.host.instancingState.explicit.set(f.bodyId, made);
      return copy;
    }
    return merged(made, undefined);
  }

  // What a class argument to an `Iterable<T>` parameter, or a reference to one, gives to infer `T`
  // from: what its `[Symbol.iterator]` method gives, which inference alone can't read.
  /** @throws {CompileError} */
  private iteratesAs(
    this: Mut<this>,
    node: Ref<TypeNode>,
    t: Type,
    at: Span,
  ): Type {
    const written = unlent(node);
    if (written.kind !== "ref" || written.name !== "Iterable") return t;
    const r =
      typeof t === "string" ? undefined : this.host.tables.typing.rec(t);
    const held = r?.kind === "ref" ? r.to : t;
    if (this.host.tables.typing.kindOf(held) !== "class") return t;
    let members = this.host.members();
    const classId = members.classIdOf(held as ClassType);
    const method = inherited(
      members.arenas(),
      members.arenas().classOf(classId),
      "methods",
      ITERATOR,
    );
    if (method === undefined) return t;
    const methodId = method.bodyId;
    const gives = members.returnOf(methodId, at);
    return r?.kind === "ref"
      ? this.host.tables.typing.refType(gives, r.mutable)
      : gives;
  }

  // A parameter typed with an interface or an object type is an implicit type parameter, so
  // each concrete argument type gets its own instance instead of being copied down. A
  // parameter property and a setter's parameter keep their type, since it is a field's, save a
  // parameter property of a function type.
  /** @throws {CompileError} */
  implicitOf(this: Mut<this>, id: BodyId): Map<usize, Bound> {
    const known = this.host.instancingState.implicits.get(id);
    if (known !== undefined) return known;
    const f = cloneSignature(this.host.tables.arenas.bodyOf(id));
    // Recorded empty first, so a parameter whose type leads back here finds none.
    this.host.instancingState.implicits.set(f.bodyId, new Map<usize, Bound>());
    // A generic class's member decides this as its definition does: a parameter of the class's
    // type parameter is one in every instance, whatever that parameter stands for.
    const classParams = this.classParamsOf(f.bodyId);
    const outer = classPlaceholders(this.host, classParams);
    let scope = merged(scopeCopy(f), outer);
    for (const [n, t] of this.explicitPlaceholders(f.bodyId)) scope.set(n, t);
    let found = new Map<usize, Bound>();
    let borrows = new Map<usize, RefType>();
    this.host.instancingState.lent.set(f.bodyId, new Map<usize, RefType>());
    let index: usize = 0;
    for (const p of f.params) {
      const i = index;
      index++;
      // A parameter whose type only each instance can compute, as `Partial<DB[T]>` in a generic
      // class's member, is typed in each instance rather than made a type parameter.
      let written: Type | undefined;
      try {
        written =
          p.type !== undefined
            ? this.host.resolveSigned(f.bodyId, scope, p.type)
            : undefined;
      } catch (e) {
        if (e instanceof CompileError && perInstance(e)) continue;
        throw e;
      }
      if (
        written !== undefined &&
        perInstanceStandIn(this.host.tables.typing, written)
      )
        continue;
      // A reference to an interface or object type is one over what it borrows.
      const w =
        written !== undefined && typeof written !== "string"
          ? this.host.tables.typing.rec(written)
          : undefined;
      const type = w?.kind === "ref" ? w.to : written;
      // An optional parameter is an Option of its type, not a type parameter, save one of an
      // interface type, which is an Option of a type parameter. One with a default holds the
      // default's type when left out, which differs from an argument's, so it stays refused. A
      // function-typed parameter property takes a closure as a declared field assigned from a
      // parameter does.
      const optional =
        p.optional &&
        (written !== type ||
          this.host.tables.typing.kindOf(type) !== "interface" ||
          this.host.tables.defaulted.has(p));
      if (type === undefined || typeof type === "string" || optional) continue;
      const t = this.host.tables.typing.rec(type);
      if (p.modifiers.length > 0 && t.kind !== "function") continue;
      if (f.accessor === true && t.kind === "interface") {
        throw catalogued(
          "E0705",
          "generics.setterInterface",
          [t.name],
          p.start,
          p.end,
        );
      }
      // A tuple's elements are inferred like any other type's parts, so it is no bound of its own.
      // A package's function or object parameter is a callback JS keeps or a JS object, its type
      // the same for every call, not a bound.
      if (
        f.accessor !== true &&
        ((t.kind === "interface" &&
          !(
            f.js !== undefined &&
            this.host.tables.typing.promiseElement(type) !== undefined
          )) ||
          (t.kind === "function" && f.js === undefined && f.foreign !== true) ||
          (t.kind === "regex" && t.any === true) ||
          (t.kind === "object" &&
            t.tuple !== true &&
            this.host.instancingState.concreteness.concrete(
              this.host.tables.typing,
              type,
            ) &&
            f.js === undefined))
      ) {
        found.set(
          i,
          type as FunctionType | InterfaceType | ObjectType | RegexType,
        );
        if (written !== type) borrows.set(i, written as RefType);
      }
    }
    this.host.instancingState.lent.set(f.bodyId, borrows);
    this.host.instancingState.implicits.set(f.bodyId, merged2(found));
    return found;
  }
}

// The path to a field of `to`, at any depth, that a value of `from` leaves out: an optional one,
// since `from` fits.
function lacks(
  typing: Ref<Typing>,
  from: Type,
  to: Type,
  path = "",
): string | undefined {
  if (typeof from === "string" || typeof to === "string") return undefined;
  const r = typing.rec(to);
  if (r.kind !== "object") return undefined;
  // A type parameter offers its bound's fields, which the type it stands for, or one member of a
  // union it stands for, may leave out.
  const own = typing.rec(from);
  if (own.kind === "param" && own.concrete !== undefined) {
    const stands = typing.unfold(own.concrete);
    const held = typing.recOf(stands);
    if (
      held?.kind === "object" ||
      held?.kind === "class" ||
      held?.kind === "union"
    )
      return lacks(typing, stands, to, path);
  }
  if (own.kind === "union") {
    for (const m of own.members) {
      const missing = lacks(typing, typing.unfold(m), to, path);
      if (missing !== undefined) return missing;
    }
    return undefined;
  }
  for (const f of r.fields) {
    if (f.name === "length" && typing.hasBuiltinLength(from)) continue;
    const found = typing.field(from, f.name);
    const at = `${path}${f.name}`;
    const deeper =
      found !== undefined ? lacks(typing, found.type, f.type, `${at}.`) : at;
    if (deeper !== undefined) return deeper;
  }
  return undefined;
}

// Whether a body may call its function-typed parameter `name` more than once: it calls it
// twice, or in a loop or a closure, which may run again, or uses it any other way, as passing
// it on. A name shadowing the parameter counts too, which only errs towards caution.
// Where a body's first statement starts, or its end when it has none.
function firstStatementAt(arenas: Ref<Arenas>, f: Ref<Body>): usize {
  const body = arenas.treeOf(f.tree);
  return body.length > 0 ? body[0]!.start : f.end;
}

function repeats(body: Ref<Stmt[]>, name: string): boolean {
  let count: Calls = { calls: 0, again: false };
  for (const s of body) callsIn({ of: "stmt", node: s }, name, false, count);
  return count.again || count.calls > 1;
}

type Calls = { calls: usize; again: boolean };

function callsIn(
  n: AnyNode,
  name: string,
  repeated: boolean,
  count: Mut<Calls>,
): void {
  if (
    n.of === "expr" &&
    n.node.kind === "call" &&
    n.node.callee.kind === "ident" &&
    n.node.callee.name === name
  ) {
    count.calls++;
    if (repeated) count.again = true;
    for (const a of n.node.args)
      callsIn({ of: "expr", node: a }, name, repeated, count);
    return;
  }
  if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name)
    count.again = true;
  if (n.of === "pattern" && n.node.kind === "ident" && n.node.name === name)
    count.again = true;
  const kind =
    n.of === "stmt" ? n.node.kind : n.of === "expr" ? n.node.kind : undefined;
  const loops =
    kind === "while" ||
    kind === "doWhile" ||
    kind === "for" ||
    kind === "forOf" ||
    kind === "forIn" ||
    kind === "arrow";
  forEachChild(n, (c) => {
    callsIn(c, name, repeated || loops, count);
  });
}

// What generic classes need from the checker.
export interface GenericClassesHost {
  tables: Tables;
  decls: Declarations;
  classes: Map<string, ClassId>;
  templates: Map<string, ClassNode & { name: string }>;
  register(c: ClassId): void;
  /** @throws {CompileError} */
  /** @throws {CompileError} */
  layout(this: Mut<this>, c: ClassId): void;
  members(this: Mut<this>): Members;
  genericClassesState: GenericClassesState;
  /** @throws {CompileError} */
  resolveType(t: TypeNode): Type;
  /** @throws {CompileError} */
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type;
}

// The type a parameter written `Mut<T>` lends, by the name `T` it is written with.
function mutOf(p: Ref<Param>): string | undefined {
  if (
    p.type === undefined ||
    p.type.kind !== "ref" ||
    p.type.name !== "Mut" ||
    p.type.args.length === 0
  )
    return undefined;
  return refName(p.type.args[0]!);
}

function refName(t: Ref<TypeNode>): string | undefined {
  return t.kind === "ref" ? t.name : undefined;
}

// What a parameter written `Ref<T>` or `Mut<T>` borrows, or its type.
function unlent(node: Ref<TypeNode>): Ref<TypeNode> {
  if (
    node.kind === "ref" &&
    (node.name === "Ref" || node.name === "Mut") &&
    node.args.length === 1
  )
    return node.args[0]!;
  return node;
}

// Whether a body's signature or code writes its type parameter `name` inside a type argument, as
// in `Box<T>`, `Lock<T>` or `T[]`; a reference, a pointer or an Option to T doesn't hold one.
function heldInArgument(
  arenas: Ref<Arenas>,
  f: Ref<Body>,
  name: string,
): boolean {
  const isT = (n: AnyNode) =>
    n.of === "typeNode" &&
    n.node.kind === "ref" &&
    n.node.name === name &&
    n.node.args.length === 0;
  const holds = (n: AnyNode) => {
    if (n.of !== "typeNode") return false;
    const t = n.node;
    if (t.kind === "array")
      return holdsNode({ of: "typeNode", node: t.element }, isT);
    return (
      t.kind === "ref" &&
      t.args.length > 0 &&
      !["Ref", "Mut", "Ptr", "MutPtr", "Option"].includes(t.name) &&
      t.args.some((a) => holdsNode({ of: "typeNode", node: a }, isT))
    );
  };
  return (
    f.params.some(
      (p) =>
        p.type !== undefined &&
        holdsNode({ of: "typeNode", node: p.type }, holds),
    ) ||
    (f.returnType !== undefined &&
      holdsNode({ of: "typeNode", node: f.returnType }, holds)) ||
    holdsNode({ of: "stmts", node: arenas.treeOf(f.tree) }, holds)
  );
}

// A value lent as `Mut<T>`, for a type parameter `T` bounded by a type that declares one of its
// read-only fields writable, could be changed there.
/** @throws {CompileError} */
function readOnlyKept<H extends InstancingHost>(
  host: Mut<H>,
  written: Ref<Param[]>,
  params: Ref<TypeParam[]>,
  bindings: Ref<Map<string, Type>>,
  argTypes: Ref<Type[]>,
  args: Ref<Expr[]>,
  name: string,
): void {
  for (let i: usize = 0; i < written.length; i++) {
    const lent = mutOf(written[i]!);
    if (lent === undefined || i >= argTypes.length) continue;
    let constraint: TypeNode | undefined = undefined;
    for (const q of params)
      if (
        constraint === undefined &&
        q.name === lent &&
        q.constraint !== undefined
      )
        constraint = cloneTypeNode(q.constraint);
    if (constraint === undefined) continue;
    const given = argTypes[i]!;
    const r =
      typeof given === "string" ? undefined : host.tables.typing.rec(given);
    const held = r !== undefined && r.kind === "ref" ? r.to : given;
    const bound = host.resolveIn(bindings, constraint);
    const unlocked = host.tables.typing.unlocks(held, bound);
    if (unlocked !== undefined)
      throw catalogued(
        "E0206",
        "generics.readOnlyLent",
        [unlocked, name, host.tables.typing.show(bound)],
        args[i]!.start,
        args[i]!.end,
      );
  }
}

// An implicit parameter's bound with the type parameters a call or a class instance decided
// replaced by what they stand for.
/** @throws {CompileError} */
function rebound<H extends InstancingHost>(
  host: Mut<H>,
  bound: Bound,
  decided: Ref<TypeMap<Type, Type>>,
): Bound {
  if (decided.size === 0) return bound;
  const [element, asyncElement, promised] = [
    host.tables.typing.generatorElement(bound),
    host.tables.typing.generatorElement(bound, true),
    host.tables.typing.promiseElement(bound),
  ];
  if (element !== undefined) {
    const yields = host.replaced(element, decided);
    return host.tables.typing.generatorInterface(yields);
  }
  const iterable = host.tables.typing.iterableElement(bound);
  if (iterable !== undefined) {
    const items = host.replaced(iterable, decided);
    return host.tables.typing.iterableInterface(items);
  }
  if (asyncElement !== undefined) {
    const yields = host.replaced(asyncElement, decided);
    return host.tables.typing.asyncGeneratorInterface(yields);
  }
  if (promised !== undefined) {
    const gives = host.replaced(promised, decided);
    const thrown = host.tables.typing.promiseThrows(bound);
    const throws =
      thrown === undefined ? undefined : host.replaced(thrown, decided);
    return host.tables.typing.promiseInterface(gives, throws);
  }
  const b = host.tables.typing.rec(bound);
  return b.kind === "function" ||
    b.kind === "object" ||
    (b.kind === "interface" && b.generic !== undefined)
    ? (host.replaced(bound, decided) as Bound)
    : bound;
}

// What an optional interface parameter stands for in a call: what the argument holds besides
// null. A call leaving it out or passing null makes an instance where it is always empty, whose
// type only needs to satisfy the bound: an array for an `Iterable`, so loops over it check, and
// otherwise `never`.
/** @throws {CompileError} */
function presentArgument<H extends InstancingHost>(
  host: Mut<H>,
  arg: Ref<Expr> | undefined,
  type: Type | undefined,
  bound: Bound,
): Type {
  const element = host.tables.typing.iterableElement(bound);
  const absent =
    element !== undefined ? host.tables.typing.arrayType(element) : "never";
  if (arg === undefined || type === undefined || type === "null") return absent;
  const r = typeof type === "string" ? undefined : host.tables.typing.rec(type);
  const held =
    r?.kind === "union" && r.members.includes("null")
      ? host.tables.typing.unionType(r.members.filter((m) => m !== "null"))
      : type;
  if (host.tables.typing.lower(held) === "never") return absent;
  return implicitArgument(host, arg, held, bound, undefined, false);
}

function shownBoth(typing: Ref<Typing>, type: Type, bound: Type): string[] {
  return [typing.show(type), typing.show(bound)];
}

// What an implicit type parameter stands for in a call: the argument's own type, which must
// satisfy the parameter's. A fresh object literal takes the declared object type instead, so
// it gets TypeScript's excess property check.
/** @throws {CompileError} */
function implicitArgument<H extends InstancingHost>(
  host: Mut<H>,
  arg: Ref<Expr>,
  type: Type,
  bound: Bound,
  lent: RefType | undefined,
  inferred: boolean,
): Type {
  const borrowed = lent !== undefined;
  // A borrowed argument stands for what it is, or what it refers to.
  const given =
    typeof type === "string" ? undefined : host.tables.typing.rec(type);
  // Looping over a generator advances it, which a shared reference to one can't.
  const referred = given?.kind === "ref" ? given.to : type;
  if (
    lent !== undefined &&
    !host.tables.typing.rec(lent).mutable &&
    host.tables.typing.iterableElement(bound) !== undefined &&
    generatorLike(host.tables.typing, referred)
  ) {
    throw catalogued(
      "E0206",
      "generics.iterableGeneratorRef",
      [],
      arg.start,
      arg.end,
    );
  }
  if (borrowed && given?.kind === "ref") type = given.to;
  else if (given?.kind === "ref") {
    throw catalogued(
      "E0202",
      "expr.moveOutOfReference",
      [],
      arg.start,
      arg.end,
    );
  }
  // A recursive type's value stands for the type it stands for.
  type = host.tables.typing.unfold(type);
  // Only an instance where an optional interface parameter was left out holds a 'never', and
  // that code never runs, so it stands in for any bound.
  if (host.tables.typing.lower(type) === "never") return "never";
  const t = typeof type === "string" ? undefined : host.tables.typing.rec(type);
  const b = host.tables.typing.rec(bound);
  // A generic function type takes a generic function value, whose calls each instantiate it.
  if (b.kind === "function" && b.generic !== undefined) {
    const held =
      t !== undefined && t.kind === "param" && t.concrete !== undefined
        ? host.tables.typing.lower(type)
        : type;
    const h =
      typeof held === "string" ? undefined : host.tables.typing.rec(held);
    // A parameter of the same generic function type is passed on as it is, the type known by
    // its signature as written.
    // ponytail: compared as shown, which misses differing bounds; compare structurally if that matters
    const family = h?.kind === "param" ? h.bound : held;
    const fam =
      family === undefined || typeof family === "string"
        ? undefined
        : host.tables.typing.rec(family);
    if (
      fam !== undefined &&
      fam.kind === "function" &&
      fam.generic !== undefined &&
      host.tables.typing.show(family!) === host.tables.typing.show(bound)
    )
      return type;
    if (h !== undefined && h.kind === "closure" && h.generic !== undefined) {
      const f = host.members().bodyIdNamed(h.generic);
      const reason =
        f !== undefined
          ? familyMismatch(f, bound as FunctionType, host.members(), {
              start: arg.start,
              end: arg.end,
            })
          : undefined;
      if (reason !== undefined && reason !== "")
        throw catalogued(
          "E0101",
          "generics.argumentBecause",
          [...shownBoth(host.tables.typing, type, bound), reason],
          arg.start,
          arg.end,
        );
      return type;
    }
    throw catalogued(
      "E0101",
      "generics.argumentGenericFunction",
      shownBoth(host.tables.typing, type, bound),
      arg.start,
      arg.end,
    );
  }
  if (b.kind === "function") {
    if (!host.tables.typing.fits(type, bound))
      throw catalogued(
        "E0101",
        "expr.argumentNotAssignable",
        shownBoth(host.tables.typing, type, bound),
        arg.start,
        arg.end,
      );
    return type;
  }
  if (b.kind === "interface") {
    const concrete =
      t !== undefined && t.kind === "param" && t.concrete !== undefined;
    const reason = unsatisfied(
      concrete ? host.tables.typing.lowerKeepingBrands(type, true) : type,
      concrete
        ? host.tables.typing.lowerInterface(bound as InterfaceType, true)
        : (bound as InterfaceType),
      host.members(),
      { start: arg.start, end: arg.end },
    );
    if (reason !== undefined && reason !== "")
      throw catalogued(
        "E0101",
        "generics.argumentBecause",
        [...shownBoth(host.tables.typing, type, bound), reason],
        arg.start,
        arg.end,
      );
    return type;
  }
  // A fresh object literal is checked against the parameter's type when it meets it, as its
  // nested literals then take their shapes from it.
  if (
    arg.kind === "object" &&
    (host.tables.typing.holdsRef(bound) ||
      !host.tables.typing.fits(type, bound))
  )
    return bound;
  if (!host.tables.typing.fits(type, bound)) {
    let err = catalogued(
      "E0101",
      "expr.argumentNotAssignable",
      shownBoth(host.tables.typing, type, bound),
      arg.start,
      arg.end,
    );
    for (const r of host.tables.typing.whyNot(type, bound))
      if (r.key === "fit.fieldMethod" || r.key === "fit.fieldAccessor")
        err.notes.push(noted(r.key, [...r.args], arg.start, arg.end));
    throw err;
  }
  // A value leaving out an optional field is copied into the parameter's type, which fills
  // it in empty; a written reference can't be, but an inferred one reads a filled-in copy, as
  // the owned parameter it stands for took one. What a type parameter stands for was checked
  // against its bound, so a reference to it is taken as it is, the field read as empty.
  const missing = lacks(host.tables.typing, type, bound);
  if (
    borrowed &&
    !inferred &&
    (host.tables.typing.kindOf(type) === "union" ||
      (missing !== undefined && missing !== ""))
  ) {
    if (t?.kind === "param") return type;
    throw catalogued(
      "E0101",
      host.tables.typing.kindOf(type) === "union"
        ? "generics.argumentUnionLent"
        : "generics.argumentReferenceMissing",
      [
        ...shownBoth(host.tables.typing, type, bound),
        missing ?? "",
        declareAs(host.tables.typing, type, arg, true),
      ],
      arg.start,
      arg.end,
    );
  }
  return arg.kind === "object" || (missing !== undefined && missing !== "")
    ? bound
    : type;
}

// A function giving a Promise, where one giving nothing is wanted, is taken as the stored callable,
// whose calls each start it as a task: a body calling it as written would drop its future unrun.
function startedAtCalls(typing: Mut<Typing>, given: Type, bound: Bound): Type {
  const b = typing.recOf(bound);
  if (b?.kind !== "function" || b.returns !== "void") return given;
  const p = typing.recOf(given);
  const held =
    p?.kind === "param" && p.concrete === undefined
      ? p.bound
      : typing.lower(given);
  const h = typing.recOf(held);
  const called = h?.kind === "dyn" ? typing.callableOf.get(h.of) : held;
  const signature = typing.recOf(called);
  if (signature?.kind !== "closure" && signature?.kind !== "function")
    return given;
  const returns = typing.lower(signature.returns);
  const r = typing.recOf(returns);
  const promise = r?.kind === "dyn" ? r.of : returns;
  return r?.kind === "future" || typing.promiseElement(promise) !== undefined
    ? typing.stored(bound)
    : given;
}

// Whether a type, lowered, is a generator.
function generatorLike(typing: Mut<Typing>, t: Type): boolean {
  const lowered = typing.lower(t);
  const r = typing.recOf(lowered);
  return r !== undefined && r.kind === "generator";
}

// The generic classes' instances so far, kept by the host between uses.
export class GenericClassesState {
  // Where each instance was first used, and each template's instances by their arguments.
  uses = new TypeMap<ClassType, { c: ClassId; at: Span; derived?: boolean }>();
  instancesOf = new Map<usize, Map<string, ClassId>>();
  // An instance made while the resolver is still being built waits for `start` to check its
  // bounds and lay it out, since both need the resolver.
  ready = false;
  // Each generic class as its definition is checked, which holds the statics every instance shares.
  defined = new Map<string, ClassId>();
  // Each instance by its class's name and the type arguments a lookup gave, before any are rc-keyed,
  // so finding one already made doesn't copy the class's declaration.
  byArgs = new Map<string, ClassId>();
}

// Generic classes: each set of type arguments declares the class again, on first use.
export class GenericClasses<H extends GenericClassesHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }
  definedClass(name: string) {
    return this.host.tables.arenas.classOf(
      this.host.genericClassesState.defined.get(name),
    );
  }

  /** @throws {CompileError} */
  start(this: Mut<this>) {
    this.host.genericClassesState.ready = true;
    let used: ClassId[] = [];
    for (const u of this.host.genericClassesState.uses.values()) used.push(u.c);
    for (const c of used) this.bounded(c);
  }

  // A generic class, like a generic body, is checked once at its definition with
  // placeholders for its type parameters, whether or not anything instantiates it.
  /** @throws {CompileError} */
  define(this: Mut<this>) {
    let templates: (ClassNode & { name: string })[] = [];
    for (const t of this.host.templates.values())
      templates.push({ ...cloneClassNode(t), name: t.name });
    while (templates.length > 0) {
      const t = templates.shift()!;
      let params: TypeParam[] = [];
      for (const p of t.typeParams) params.push(cloneTypeParam(p));
      let args: Type[] = [];
      for (const a of classPlaceholders(this.host, params).values())
        args.push(a);
      let roots: AnyNode[] = [];
      for (const m of t.members) roots.push({ of: "classMember", node: m });
      for (const i of t.implements) roots.push({ of: "typeNode", node: i });
      checkVariance(t.typeParams, roots);
      const name = t.name;
      const at = { start: t.start, end: t.end };
      const made = this.classInstance(t, args, at, false);
      this.host.genericClassesState.defined.set(name, made);
    }
  }

  /** @throws {CompileError} */
  classNamed(
    this: Mut<this>,
    name: string,
    args: Type[],
    at: Span,
    derived = false,
  ): ClassType | undefined {
    const c = this.host.tables.arenas.classOf(this.host.classes.get(name));
    if (c !== undefined && args.length > 0)
      throw catalogued("E0106", "resolve.notGeneric", [name], at.start, at.end);
    if (c !== undefined) return c.type;
    let keys: string[] = [];
    for (const t of args) keys.push(this.host.tables.typing.keyId(t));
    const known = `${name}|${derived}|${keys.join(",")}`;
    const made = this.host.genericClassesState.byArgs.get(known);
    if (made !== undefined) return this.host.tables.arenas.classOf(made).type;
    const template = this.host.templates.get(name);
    if (template === undefined) return undefined;
    const given = derived
      ? args
      : rcKeyed(this.host.tables.typing, template, args, at);
    const id = this.classInstance(template, given, at, derived);
    this.host.genericClassesState.byArgs.set(known, id);
    return this.host.tables.arenas.classOf(id).type;
  }

  // The class a generic class's type arguments make, declared on first use, checked for its
  // Limit generic class instantiation by argument nesting depth, not total instance count.
  private argumentDepth(
    typing: Ref<Typing>,
    t: Type,
    seen: Mut<TypeSet<Type>>,
    memo: Mut<TypeMap<Type, usize>>,
    depth: usize,
  ): usize {
    if (depth > 64 || typeof t === "string" || seen.has(t)) return depth;
    const cached = memo.get(t);
    if (cached !== undefined) return depth + cached;
    const r = typing.recRef(t);
    seen.add(t);
    let best = depth;
    let hitCycle = false;
    const check = (u: Type) => {
      if (best > 64) return;
      if (typeof u !== "string" && seen.has(u)) {
        hitCycle = true;
        return;
      }
      const d = this.argumentDepth(typing, u, seen, memo, depth + 1);
      if (d > best) best = d;
    };
    switch (r.kind) {
      case "class":
        if (r.generic !== undefined) for (const a of r.generic.args) check(a);
        break;
      case "dyn":
        check(r.of);
        break;
      case "interface":
        if (r.generic !== undefined) for (const a of r.generic.args) check(a);
        break;
      case "array":
      case "fixed":
        check(r.element);
        break;
      case "map":
        check(r.key);
        check(r.value);
        break;
      case "union":
        for (const m of r.members) check(m);
        break;
      case "object":
        for (const f of r.fields) check(f.type);
        if (r.rest !== undefined) check(r.rest);
        break;
      case "ref":
      case "pointer":
        check(r.to);
        break;
      case "brand":
        check(r.base);
        break;
      case "interior":
      case "shared":
      case "block":
        check(r.of);
        break;
      case "variant":
        for (const a of r.args) check(a);
        for (const f of r.fields) check(f.type);
        break;
      case "function":
      case "closure":
        for (const p of r.params) check(p);
        check(r.returns);
        break;
      case "param":
        if (r.concrete !== undefined) check(r.concrete);
        break;
      case "recursive":
        for (const a of r.args) check(a);
        break;
      default:
        break;
    }
    seen.delete(t);
    if (!hitCycle && best <= 64) memo.set(t, best - depth);
    return best;
  }

  // bounds, and named like `Box<i64>`.
  /** @throws {CompileError} */
  private classInstance(
    this: Mut<this>,
    template: ClassNode & { name: string },
    given: Ref<Type[]>,
    at: Span,
    derived: boolean,
  ): ClassId {
    for (const a of given) {
      if (typeof a === "string") continue;
      const r = this.host.tables.typing.rec(a);
      if (
        (r.kind === "function" || r.kind === "closure") &&
        r.generic !== undefined
      )
        throw unsupported("unsupported.genericFunctionTypesTypeArguments", at);
    }
    for (const a of given) unboxedClosure(this.host.tables.typing, a, at);
    let held: Type[] = [];
    for (const t of given) held.push(this.host.tables.typing.heldArgument(t));
    const args = withDefaults(this.host, template.typeParams, held, undefined);
    const count = template.typeParams.length;
    if (args.length !== count) {
      throw catalogued(
        "E0106",
        count === 1 ? "generics.expectsTypeArg" : "generics.expectsTypeArgs",
        [template.name, `${count}`, `${args.length}`],
        at.start,
        at.end,
      );
    }
    if (!this.host.genericClassesState.instancesOf.has(template.id))
      this.host.genericClassesState.instancesOf.set(
        template.id,
        new Map<string, ClassId>(),
      );
    let keys: string[] = [];
    for (const t of args) keys.push(this.host.tables.typing.keyId(t));
    const key = keys.join(",");
    const found = this.host.genericClassesState.instancesOf
      .get(template.id)!
      .get(key);
    if (found !== undefined) return found;
    if (
      args.some(
        (a) =>
          this.argumentDepth(
            this.host.tables.typing,
            a,
            new TypeSet<Type>(),
            new TypeMap<Type, usize>(),
            0,
          ) > 64,
      )
    )
      throw catalogued(
        "E0113",
        "generics.neverEnds",
        [template.name],
        at.start,
        at.end,
      );
    for (const a of args)
      if (
        typeof a !== "string" &&
        this.host.tables.typing.kindOf(a) === "interface"
      )
        throw catalogued(
          "E0115",
          "generics.interfaceArgument",
          [],
          at.start,
          at.end,
        );
    let scope = new Map<string, Type>();
    for (let i: usize = 0; i < count; i++)
      scope.set(template.typeParams[i]!.name, args[i]!);
    let shown: string[] = [];
    for (const t of args) shown.push(this.host.tables.typing.show(t));
    if (weakKeyed(template) && shown.length > 0) shown[0] = `Rc<${shown[0]!}>`;
    const id = declareClass(
      this.host.tables,
      template,
      `${template.name}<${shown.join(", ")}>`,
      scope,
    );
    let byKey = this.host.genericClassesState.instancesOf.get(template.id)!;
    byKey.set(key, id);
    this.host.genericClassesState.instancesOf.set(template.id, byKey);
    const type = this.host.tables.arenas.classOf(id).type;
    // The type model finds a class's instance by the same key.
    this.host.tables.typing.noteClassInstance(template.name, key, type);
    this.host.register(id);
    this.host.genericClassesState.uses.set(type, {
      c: id,
      at: { start: at.start, end: at.end },
      derived,
    });
    let lowered: Type[] = [];
    let changed = false;
    for (const a of args) {
      const l = this.host.tables.typing.lowerKeepingBrands(a);
      if (l !== a) changed = true;
      lowered.push(l);
    }
    if (changed) this.classInstance(template, lowered, at, true);
    if (this.host.genericClassesState.ready) this.bounded(id);
    return id;
  }

  // A generic class's type arguments must satisfy their bounds, checked where it is first used.
  // One made from another's arguments, as lowering makes one holding a brand's base or a member
  // views its class through its type parameters, was checked as that other.
  /** @throws {CompileError} */
  private bounded(this: Mut<this>, id: ClassId) {
    const c = this.host.tables.arenas.classOf(id);
    const use = this.host.genericClassesState.uses.get(c.type)!;
    if (use.derived !== true) {
      let scope = new Map<string, Type>();
      for (const [n, t] of c.scope) scope.set(n, t);
      let params: TypeParam[] = [];
      for (const p of this.host.tables.arenas.classNodeOf(id).typeParams)
        params.push(cloneTypeParam(p));
      for (const p of params) {
        if (p.constraint === undefined) continue;
        const bound = this.host.resolveIn(scope, p.constraint);
        // A bound over an instance made with placeholders, as `T extends keyof DB` is in a generic
        // body's definition, is checked by each concrete instance instead.
        if (perInstanceStandIn(this.host.tables.typing, bound)) continue;
        let members = this.host.members();
        checkBound(scope.get(p.name)!, bound, members, use.at);
        checkPlainData(
          this.host.tables,
          p.constraint,
          scope.get(p.name)!,
          use.at,
        );
      }
    }
    this.host.layout(id);
  }

  // The class a `new` builds; a generic one's type arguments come from the expression or are
  // inferred from the constructor's arguments.
  /** @throws {CompileError} */
  construct(
    this: Mut<this>,
    name: string,
    typeArgs: Ref<TypeNode[]>,
    argTypes: Type[],
    at: Ref<Span>,
  ): Ref<ClassInfo> | undefined {
    const c = this.host.tables.arenas.classOf(this.host.classes.get(name));
    if (c !== undefined && typeArgs.length > 0)
      throw catalogued("E0106", "resolve.notGeneric", [name], at.start, at.end);
    const template = this.host.templates.get(name);
    if (template === undefined) return c;
    if (typeArgs.length > 0) {
      let args: Type[] = [];
      for (const t of typeArgs)
        args.push(this.host.resolveType(cloneTypeNode(t)));
      const keyed = rcKeyed(this.host.tables.typing, template, args, {
        start: at.start,
        end: at.end,
      });
      const made = this.classInstance(
        named(template),
        keyed,
        { start: at.start, end: at.end },
        false,
      );
      return this.host.tables.arenas.classOf(made);
    }
    const firstArg = argTypes.length >= 1 ? argTypes[0]! : undefined;
    let bindings = this.inferred(
      named(template),
      argTypes,
      { start: at.start, end: at.end },
      new NodeSet<ClassNode>(),
    );
    let defaultedNames = new Set<string>();
    for (const p of template.typeParams) {
      if (!bindings.has(p.name) && p.default !== undefined) {
        const d = this.host.resolveIn(bindings, p.default);
        bindings.set(p.name, this.host.tables.typing.heldArgument(d));
        defaultedNames.add(p.name);
      } else if (bindings.has(p.name) && p.constraint === undefined) {
        bindings.set(
          p.name,
          this.host.tables.typing.widenLet(bindings.get(p.name)!),
        );
      }
      if (!bindings.has(p.name)) {
        if (
          template.start >= STD_BASE &&
          template.name === "WeakRef" &&
          firstArg !== undefined &&
          !isRcType(this.host.tables.typing, firstArg)
        )
          throw catalogued(
            "E0107",
            "generics.weakRefArg",
            [
              this.host.tables.typing.show(
                unwrappedRc(this.host.tables.typing, firstArg),
              ),
            ],
            at.start,
            at.end,
          );
        throw catalogued(
          "E0104",
          "generics.cantInfer",
          [p.name],
          at.start,
          at.end,
        );
      }
    }
    let args: Type[] = [];
    for (const p of template.typeParams) {
      let type = bindings.get(p.name)!;
      if (!defaultedNames.has(p.name) && p.constraint !== undefined) {
        const widened = this.host.tables.typing.widenLet(type);
        if (widened !== type) {
          const bound = this.host.resolveIn(bindings, p.constraint);
          if (this.host.tables.typing.fits(widened, bound)) {
            type = widened;
            bindings.set(p.name, type);
          }
        }
      }
      args.push(type);
    }
    const made = this.classInstance(
      template,
      args,
      { start: at.start, end: at.end },
      false,
    );
    return this.host.tables.arenas.classOf(made);
  }

  // A class with no constructor of its own takes its base's parameters, so its type arguments
  // are inferred through the base's, as its `extends` clause passes them on.
  /** @throws {CompileError} */
  private inferred(
    this: Mut<this>,
    template: ClassNode & { name: string },
    argTypes: Type[],
    at: Span,
    seen: NodeSet<ClassNode>,
  ): Map<string, Type> {
    let names = new Set<string>();
    for (const p of template.typeParams) names.add(p.name);
    let bindings = new Map<string, Type>();
    let hasConstructor = false;
    for (const m of template.members) {
      if (m.kind !== "constructor" || m.body === undefined || hasConstructor)
        continue;
      hasConstructor = true;
      for (let i: usize = 0; i < m.params.length; i++) {
        if (m.params[i]!.type !== undefined && i < argTypes.length)
          infer(
            this.host.tables,
            this.host.decls,
            m.params[i]!.type!,
            argTypes[i]!,
            names,
            bindings,
            { start: at.start, end: at.end },
          );
      }
    }
    let baseName: string | undefined = undefined;
    if (
      template.extends !== undefined &&
      template.extends.kind === "instantiation" &&
      template.extends.expr.kind === "ident"
    )
      baseName = template.extends.expr.name;
    const found =
      baseName !== undefined ? this.host.templates.get(baseName) : undefined;
    if (
      hasConstructor ||
      found === undefined ||
      seen.has(found) ||
      template.extends === undefined ||
      template.extends.kind !== "instantiation"
    )
      return bindings;
    const base = named(found);
    seen.add(cloneClassNode(template));
    let passed: TypeNode[] = [];
    for (const a of template.extends.typeArgs) passed.push(cloneTypeNode(a));
    let params: string[] = [];
    for (const p of base.typeParams) params.push(p.name);
    const given = this.inferred(
      base,
      argTypes.slice(),
      { start: at.start, end: at.end },
      seen,
    );
    for (let i: usize = 0; i < params.length; i++) {
      const g = given.get(params[i]!);
      if (g !== undefined && i < passed.length)
        infer(
          this.host.tables,
          this.host.decls,
          passed[i]!,
          g,
          names,
          bindings,
          { start: at.start, end: at.end },
        );
    }
    return bindings;
  }
}
