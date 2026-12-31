import type { Declarations, Tables } from "./compilation.fsh";
import { fileIndexAt, writtenAt, type SourceFile } from "./program.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import { holdsNull } from "./defaults.fsh";
import type {
  EnumMember,
  Expr,
  Interface,
  Param,
  PropertyName,
  Span,
  Stmt,
  TupleElement,
  TypeAlias,
  TypeMember,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import {
  forEachChild,
  nextId,
  reborrowNode,
  walkWhile,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import type { DataEnum, EnumInfo, EnumInstance } from "./enums.fsh";
import {
  cloneEnumMember,
  cloneParam,
  cloneStmt,
  cloneTypeAlias,
  cloneTypeMember,
  cloneTypeNode,
  cloneTypeParam,
} from "./rebuild.fsh";
import {
  SIMD_MASKS,
  SIMD_TYPES,
  simdTypeNamed,
  unitPowers,
  isNumeric,
  type UnionType,
  type InteriorRecord,
  TypeMap,
  TypeSet,
  ANY_REGEX,
  INTERIORS,
  type RecursiveType,
  isFloat,
  splitTemplate,
  type BlockType,
  isInteger,
  typedNamed,
  type MapType,
  type Integer,
  type ClassType,
  type Field,
  type InteriorType,
  type SharedType,
  type InterfaceType,
  type LiteralType,
  type Method,
  type ObjectType,
  type ParamType,
  type Type,
  type Typing,
  type VariantType,
  type FunctionType,
  type BrandHow,
  type Refinement,
  refinementText,
  integerInfo,
  type FamilyNode,
  type BlockRecord,
  type ArrayType,
  type FutureType,
  type RefType,
  type ClosureType,
  copyField,
  copyMethod,
} from "./typing.fsh";
import { rustClassOf } from "./rust.fsh";
import { same } from "./interfaces.fsh";
import { typeForm, unsupported } from "./unsupported.fsh";
import { symbolKey } from "./keys.fsh";
import { byteSize } from "./sizes.fsh";
import {
  openParam,
  standIn,
  TypeFunctions,
  UTILITIES,
  type TypeFunctionsHost,
  unboxedClosure,
  collection,
  perInstanceStandIn,
  perInstance,
} from "./typefns.fsh";
import { mutates, owns, spellsUndefined } from "./classes.fsh";
import type { BodyId, LocalId } from "./arenas.fsh";

// Type annotations and the top-level type aliases they name, resolved to the checker's types.

// Aliases, classes and interfaces share one namespace of type names; `named` says whether a
// class, template, interface or enum already has the alias's name.
/** @throws {CompileError} */
export function addAlias(
  aliases: Mut<Map<string, TypeAlias>>,
  s: TypeAlias,
  named: boolean,
) {
  typeName(s.name, s, aliases.has(s.name) || named);
  aliases.set(s.name, s);
}

// Only an interface declaration declares statics: an object type has no class to satisfy them.
/** @throws {CompileError} */
function refuseStatics(members: Ref<TypeMember[]>): void {
  for (const m of members)
    if (m.kind === "method" && m.static === true)
      throw catalogued(
        "E0702",
        "resolve.staticOutsideInterface",
        [],
        m.start,
        m.end,
      );
}

// An object type with a method describes values by what they do, as an interface does, so an
// alias of one is that interface.
/** @throws {CompileError} */
export function traitAlias(
  ids: Mut<Ids>,
  a: Ref<TypeAlias>,
): Interface | undefined {
  const t: Ref<TypeNode> = a.type;
  if (t.kind !== "object" || !t.members.some((m) => m.kind === "method"))
    return undefined;
  refuseStatics(t.members);
  let typeParams: TypeParam[] = [];
  for (const p of a.typeParams) typeParams.push(cloneTypeParam(p));
  let members: TypeMember[] = [];
  for (const m of t.members) members.push(cloneTypeMember(m));
  return {
    id: nextId(ids),
    kind: "interface",
    name: a.name,
    typeParams,
    extends: [],
    members,
    start: a.start,
    end: a.end,
  };
}

// Whether a parameter is written as a tag's strings, a string array: `comptime` for a tag whose
// code over them runs while compiling, or not for one that runs on them at run time.
export function tagStrings(p: Ref<Param> | undefined): boolean {
  if (p === undefined || p.type === undefined) return false;
  if (p.type.kind === "ref") return p.type.name === "TemplateStringsArray";
  return (
    p.type.kind === "array" &&
    p.type.element.kind === "ref" &&
    p.type.element.name === "string"
  );
}

/** @throws {CompileError} */
export function paramName(p: Ref<Param>): string {
  if (p.pattern.kind !== "ident")
    throw unsupported("unsupported.destructuringPatterns", {
      start: p.pattern.start,
      end: p.pattern.end,
    });
  return p.pattern.name;
}

// A parameter's name in a function type, ending in '?' when a call may leave it out.
/** @throws {CompileError} */
function signatureName(p: Ref<Param>): string {
  return p.optional ? `${paramName(p)}?` : paramName(p);
}

// Whether a signature's last parameter gathers the rest of a call's arguments, refusing one
// written anywhere else.
/** @throws {CompileError} */
export function restLast(params: Ref<Param[]>): boolean {
  for (let i: usize = 0; i + 1 < params.length; i++) {
    const p: Ref<Param> = params[i]!;
    if (p.rest)
      throw new CompileError(
        "E0408",
        "a rest parameter has to be the last one, since it takes every argument after those before it",
        p.start,
        p.end,
      );
  }
  return params.length > 0 && params[params.length - 1]!.rest;
}

// The classes every program's prelude declares.
const STD_CLASSES = new Set([
  "AbortError",
  "IoError",
  "TextEncoder",
  "TextDecoder",
]);

/** @throws {CompileError} */
// `taken` says whether a type of the name is already declared.
export function typeName(name: string, at: Ref<Span>, taken: boolean) {
  if (BUILT_IN_TYPES.has(name))
    throw catalogued(
      "E0407",
      "resolve.builtInTypeName",
      [name],
      at.start,
      at.end,
    );
  if (STD_CLASSES.has(name) && taken)
    throw catalogued("E0407", "resolve.stdClassName", [name], at.start, at.end);
  if (taken)
    throw catalogued(
      "E0402",
      "resolve.duplicateTypeName",
      [name],
      at.start,
      at.end,
    );
}

// A field holds a value, and an interface type describes values without being one. A
// function type in a field would be a boxed callable, which needs the heap.
/** @throws {CompileError} */
export function storable(
  typing: Mut<Typing>,
  written: Type,
  at: Ref<Span>,
): Type {
  const w = typeof written === "string" ? undefined : typing.rec(written);
  if (w?.kind === "function" && w.generic !== undefined)
    throw catalogued(
      "E0115",
      "resolve.fieldGenericFunction",
      [],
      at.start,
      at.end,
    );
  const type = typing.stored(written);
  const r = typeof type === "string" ? undefined : typing.rec(type);
  if (r?.kind === "interface") {
    throw catalogued(
      "E0115",
      "resolve.fieldInterface",
      [r.name],
      at.start,
      at.end,
    );
  }
  if (r?.kind === "closure")
    throw unsupported("unsupported.functionsStoredInFields", at);
  return type;
}

// What resolving asks of the checker: the class a name and type arguments refer to, a generic
// one instantiated on first use; a class laid out, saying whether its fields are known yet; the
// type of a value `typeof` names; whether a type fits another as `extends` asks; and the type
// names in sight at an offset, for suggestions.
/** @throws {CompileError} */
export type InScope<T> = () => T;

export interface ResolverHost {
  tables: Tables;
  decls: Declarations;
  enums: Map<string, EnumInfo>;
  // An enum's type and a member of it, read once the enum is settled.
  /** @throws {CompileError} */
  enumType(this: Mut<this>, name: string): Type;
  /** @throws {CompileError} */
  enumMember(
    this: Mut<this>,
    name: string,
    member: string,
  ): LiteralType | undefined;
  resolverState: ResolverState;
  /** @throws {CompileError} */
  classNamed(
    this: Mut<this>,
    name: string,
    args: Type[],
    at: Span,
  ): ClassType | undefined;
  /** @throws {CompileError} */
  fieldsLaid(this: Mut<this>, c: ClassType): boolean;
  /** @throws {CompileError} */
  valueType(this: Mut<this>, name: string, at: Span, shadowed: boolean): Type;
  /** @throws {CompileError} */
  conforms(this: Mut<this>, from: Type, to: Type, at: Span): boolean;
  // A class's constructor parameter types, or undefined when no class has the name.
  /** @throws {CompileError} */
  constructorParams(
    this: Mut<this>,
    name: string,
    at: Span,
  ): Type[] | undefined;
  // A class's instance type, or undefined when no class has the name.
  /** @throws {CompileError} */
  classInstanceType(
    this: Mut<this>,
    name: string,
    at: Span,
  ): ClassType | undefined;
  typeNames(at: usize): string[];
  /** @throws {CompileError} */
  replaced(this: Mut<this>, t: Type, swap: Ref<TypeMap<Type, Type>>): Type;
  /** @throws {CompileError} */
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type;
}

// What a body being checked keeps in sight of a type written in it: its parameters, read from the
// body, the scopes its checker opens and closes as it goes, and the sight of the body it is written
// in. Kept here rather than in the checker, so resolving a `typeof` reads it without reaching back
// into the checker.
export type Sight = {
  body: BodyId;
  scopes: Map<string, LocalId>[];
  outer: usize | undefined;
};
// An `Extract` or `Exclude` waiting for the alias it reads to be made, by that alias's key.
// `read` is what it filters: that alias, another waiting type, as `Extract<Exclude<S, X>, Y>`
// reads, or a union holding that alias as a member.
type Waiting = {
  key: string;
  back: RecursiveType;
  read: Type;
  over: Type;
  exclude: boolean;
  at: Span;
};

// The alias each written alias has resolved first. In a group of aliases that name one another,
// a type read inside one member while the group is still being made meets placeholders for the
// others, so the group is always entered at one fixed member, the one declared first, and its
// types don't depend on which alias a program reads first.
function aliasRoots(
  aliases: Ref<Map<string, TypeAlias>>,
  files: Ref<SourceFile[]>,
): Map<string, string> {
  let names: string[] = [];
  for (const n of aliases.keys()) names.push(n);
  let edges = new Map<string, string[]>();
  for (const n of names) {
    let out: string[] = [];
    walkWhile({ of: "typeNode", node: aliases.get(n)!.type }, (x) => {
      if (
        x.of === "typeNode" &&
        x.node.kind === "ref" &&
        aliases.has(x.node.name) &&
        !out.includes(x.node.name)
      )
        out.push(x.node.name);
      return true;
    });
    edges.set(n, out);
  }
  let reach = new Map<string, Set<string>>();
  for (const n of names) {
    let seen = new Set<string>();
    let stack: string[] = [];
    const direct = edges.get(n)!;
    for (const m of direct) stack.push(m);
    while (stack.length > 0) {
      const m = stack.pop()!;
      if (seen.has(m)) continue;
      seen.add(m);
      const next = edges.get(m)!;
      for (const k of next) if (!seen.has(k)) stack.push(k);
    }
    reach.set(n, seen);
  }
  let roots = new Map<string, string>();
  for (const n of names) {
    const reached = reach.get(n)!;
    if (!reached.has(n)) continue;
    let group: string[] = [n];
    for (const m of reached) if (m !== n && reach.get(m)!.has(n)) group.push(m);
    let root = n;
    let rootIdx = fileIndexAt(files, aliases.get(root)!.start);
    let rootPath = rootIdx < 0 ? "" : files[rootIdx as usize]!.file;
    let rootOffset =
      rootIdx < 0
        ? aliases.get(root)!.start
        : writtenAt(files, aliases.get(root)!.start) -
          files[rootIdx as usize]!.base;
    for (const m of group) {
      const mStart = aliases.get(m)!.start;
      const mIdx = fileIndexAt(files, mStart);
      const mPath = mIdx < 0 ? "" : files[mIdx as usize]!.file;
      const mOffset =
        mIdx < 0
          ? mStart
          : writtenAt(files, mStart) - files[mIdx as usize]!.base;
      if (
        mPath < rootPath ||
        (mPath === rootPath && mOffset < rootOffset) ||
        (mPath === rootPath && mOffset === rootOffset && m < root)
      ) {
        root = m;
        rootPath = mPath;
        rootOffset = mOffset;
      }
    }
    if (root !== n) roots.set(n, root);
  }
  return roots;
}
// Whether a type is written as a function type, alone or beside others.
function writesFunction(t: Ref<TypeNode>): boolean {
  if (t.kind === "union") return t.types.some((u) => writesFunction(u));
  return t.kind === "function";
}

// The literal value a written object type, or an intersection holding one, declares for `name`.
function writtenLiteral(
  node: Ref<TypeNode>,
  name: string,
): string | bigint | boolean | undefined {
  if (node.kind === "object") {
    for (const m of node.members) {
      if (
        m.kind === "property" &&
        m.name === name &&
        m.type !== undefined &&
        m.type.kind === "literal"
      ) {
        const v: Ref<Expr> = m.type.value;
        if (v.kind === "string" || v.kind === "bool") return v.value;
        if (v.kind === "int") return v.value;
        if (v.kind === "unary" && v.op === "-" && v.operand.kind === "int")
          return -v.operand.value;
      }
    }
    return undefined;
  }
  if (node.kind === "intersection") {
    for (const t of node.types) {
      const k = writtenLiteral(t, name);
      if (k !== undefined) return k;
    }
  }
  return undefined;
}

// The fields of an object type that hold a literal value, as `kind` in `{ kind: "block" }`.
function literalFields(
  typing: Ref<Typing>,
  t: Type,
): { name: string; value: string | bigint | boolean }[] {
  if (typeof t === "string") return [];
  const r = typing.rec(t);
  if (r.kind !== "object") return [];
  let found: { name: string; value: string | bigint | boolean }[] = [];
  for (const f of r.fields) {
    if (typeof f.type === "string") continue;
    const k = typing.rec(f.type);
    if (k.kind === "literal") found.push({ name: f.name, value: k.value });
  }
  return found;
}

// What resolving has made and where it is, kept by the host between uses.
export class ResolverState {
  // What was being resolved as each class layout under way began: an alias met again inside one
  // reads the fields of a class whose own field types need it.
  layouts: Set<string>[] = [];
  resolved = new Map<string, Type>();
  // What each of those made inside a type still being made is waiting on: once that is made, the
  // alias is resolved again, as what it is written as would be.
  unfinished = new Map<string, RecursiveType[]>();
  resolving = new Set<string>();
  // The function types being resolved the first time. One met again inside itself is resolved
  // there, since a type it leads to holds it as a stored callable and not behind a pointer.
  signing = new Set<string>();
  // The alias each written alias resolves first, worked out once from the declarations.
  aliasRoots = new Map<string, string>();
  aliasRootsMade = false;
  // The aliases other aliases are rooted at, and each alias of such a group by the type it
  // resolved to: a field of one of those types, written inside its own group, leads back to the
  // type holding it, so it is stored behind a pointer.
  groupRoots = new Set<string>();
  groupTypes = new TypeMap<Type, string>();
  // Where an alias instance leads back to itself, by its key, and the alias each is made from.
  recursives = new Map<string, RecursiveType>();
  recursiveAliases = new TypeMap<RecursiveType, string>();
  // Each `Extract` or `Exclude` read over an alias still being made, given its type once the
  // alias is made.
  waiting: Waiting[] = [];
  traits = new Map<usize, Map<string, InterfaceType>>();
  // Each combined interface `A & B`, by its sides.
  combined = new Map<string, InterfaceType>();
  // Each object type with a method written in place, as the interface it stands for.
  inline = new Map<string, Interface>();
  // The interface standing for each shape of inline object type with a method.
  shapes = new Map<string, InterfaceType>();
  // The type parameters in scope, bound to what they stand for in the body being checked.
  scope = new Map<string, Type>();
  // Above zero while a generic alias is checked with placeholders, before any use.
  deferring = 0;
  // How many alias instances computing the outermost type has needed, against the budget.
  computed = 0;
  // Where the `Range`, `MinLength` or `MaxLength` being resolved starts when it is a side of an
  // intersection, the one place a refinement may be written.
  refinable: usize | undefined = undefined;
  // Every body's sight, by the index its checker holds, and the one types are resolved in, which
  // `typeof` can't name the locals and parameters of yet; unset where only top-level names are.
  sights: Sight[] = [];
  sight: usize | undefined = undefined;
  // The sight of each body's signature, which sees only its parameters, made once per body.
  signatures = new Map<BodyId, usize>();
  // The data-carrying enums being made, to catch one that holds itself.
  making = new Map<usize, string>();
  // Each data-carrying enum's instances, by enum and type arguments.
  enumInstances = new Map<string, EnumInstance>();
  // Where a data-carrying enum instance holds itself, by enum and type arguments.
  enumBlocks = new Map<string, RecursiveType>();
  // The node of the `extends` clause being resolved, which may name an abstract class.
  base: usize | undefined = undefined;
}

// Resolves type annotations and aliases. A generic alias is checked with placeholders for its
// type parameters, and resolved again per set of type arguments.
export class Resolver<H extends ResolverHost> implements TypeFunctionsHost {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }
  private recOf<T extends Type>(t: T | undefined) {
    return t === undefined || typeof t === "string"
      ? undefined
      : this.host.tables.typing.rec(t as Exclude<T, string>);
  }
  private kindOf(t: Type | undefined) {
    return this.host.tables.typing.kindOf(t);
  }
  // A class laid out for a type-level function, with no names in sight.
  /** @throws {CompileError} */
  fieldsKnown(this: Mut<this>, c: ClassType): boolean {
    let resolving = new Set<string>();
    for (const name of this.host.resolverState.resolving) resolving.add(name);
    this.host.resolverState.layouts.push(resolving);
    const outer = this.enterSight(undefined);
    try {
      return this.host.fieldsLaid(c);
    } finally {
      this.host.resolverState.sight = outer;
      this.host.resolverState.layouts.pop();
    }
  }
  isDeferring(): boolean {
    return this.host.resolverState.deferring > 0;
  }
  /** @throws {CompileError} */
  conforms(this: Mut<this>, from: Type, to: Type, at: Ref<Span>): boolean {
    // An alias met again while it is still being made has no shape yet, as when `Extract<Stmt, ...>`
    // is read inside a member `Stmt` holds; a member of a discriminated union says its
    // discriminant where it is declared, which decides it.
    const decided = this.decidedWhilePending(from, to);
    if (decided !== undefined) return decided;
    return this.host.conforms(from, to, { start: at.start, end: at.end });
  }
  // Whether an alias still being made fits `to`, by the literal fields written where it's declared;
  // undefined when they don't settle it.
  private decidedWhilePending(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): boolean | undefined {
    if (typeof from === "string") return undefined;
    const r = this.host.tables.typing.rec(from);
    if (r.kind !== "recursive" || r.of !== "never") return undefined;
    const aliasName =
      this.host.resolverState.recursiveAliases.get(from as RecursiveType) ??
      r.name;
    const alias = this.host.decls.aliases.get(aliasName);
    if (alias === undefined) return undefined;
    const wanted = literalFields(this.host.tables.typing, to);
    let settled = wanted.length > 0;
    for (const { name, value } of wanted) {
      const written = writtenLiteral(alias.type, name);
      if (written === undefined) settled = false;
      else if (written !== value) return false;
    }
    return settled ? true : undefined;
  }
  // `Extract` or `Exclude` over an alias still being made, which its written members don't settle,
  // has no members to read yet, so it stands as a recursive type given its type once the alias is
  // made, whichever member of the alias's group was entered first.
  private waitFor(
    this: Mut<this>,
    name: string,
    args: Ref<Type[]>,
    at: Ref<Span>,
  ): RecursiveType | undefined {
    if (name !== "Extract" && name !== "Exclude") return undefined;
    const from = args[0]!;
    const over = args[1]!;
    if (typeof from === "string") return undefined;
    const r = this.host.tables.typing.rec(from);
    let key: string | undefined = undefined;
    if (r.kind === "union") key = this.pendingMember(r.members, over);
    else {
      if (r.kind !== "recursive" || r.of !== "never") return undefined;
      if (this.decidedWhilePending(from, over) !== undefined) return undefined;
      for (const [k, t] of this.host.resolverState.recursives)
        if (t === from && this.host.resolverState.resolving.has(k)) key = k;
      for (const w of this.host.resolverState.waiting)
        if (w.back === from) key = w.key;
    }
    if (key === undefined) return undefined;
    const back = this.host.tables.typing.recursiveType(
      `${name}<${this.host.tables.typing.show(from)}, ${this.host.tables.typing.show(over)}>`,
      [from, over],
    );
    for (const w of this.host.resolverState.waiting)
      if (w.back === back) return back;
    this.host.resolverState.waiting.push({
      key: key,
      back,
      read: from,
      over,
      exclude: name === "Exclude",
      at: { start: at.start, end: at.end },
    });
    return back;
  }
  // The key of an alias a union holds while that alias is still being made, as when a member of
  // the union is entered before the union is, and its written members don't decide whether it
  // fits `over`; a member that is a waiting `Extract` or `Exclude` counts by the alias it waits
  // on. Of several, the one entered first, which is made last.
  private pendingMember(
    this: Mut<this>,
    members: Ref<Type[]>,
    over: Type,
  ): string | undefined {
    let keys = new Set<string>();
    for (const m of members) {
      if (typeof m === "string") continue;
      const mr = this.host.tables.typing.rec(m);
      if (
        mr.kind !== "recursive" ||
        mr.of !== "never" ||
        this.decidedWhilePending(m, over) !== undefined
      )
        continue;
      for (const [k, t] of this.host.resolverState.recursives)
        if (t === m) keys.add(k);
      for (const w of this.host.resolverState.waiting)
        if (w.back === m) keys.add(w.key);
    }
    for (const k of this.host.resolverState.resolving)
      if (keys.has(k)) return k;
    return undefined;
  }
  // The `Extract` and `Exclude` waiting on an alias, given their types now that it is made.
  /** @throws {CompileError} */
  private settleWaiting(this: Mut<this>, key: string) {
    let ready: Waiting[] = [];
    let rest: Waiting[] = [];
    while (this.host.resolverState.waiting.length > 0) {
      const w = this.host.resolverState.waiting.pop()!;
      if (w.key === key) ready.push(w);
      else rest.push(w);
    }
    // Popped last first, so turned back: one read inside another is settled first.
    rest.reverse();
    ready.reverse();
    this.host.resolverState.waiting = rest;
    for (const w of ready) {
      const at: Span = { start: w.at.start, end: w.at.end };
      const r = this.recOf(w.read);
      const read = r?.kind === "recursive" ? r.of : w.read;
      // What it reads may itself hold an alias still being made, entered before this one.
      const u = this.recOf(read);
      let later =
        u?.kind === "union" ? this.pendingMember(u.members, w.over) : undefined;
      for (const o of this.host.resolverState.waiting)
        if (o.back === w.read) later = o.key;
      if (later !== undefined) {
        this.host.resolverState.waiting.push({
          key: later,
          back: w.back,
          read: w.read,
          over: w.over,
          exclude: w.exclude,
          at,
        });
        continue;
      }
      const kept = this.typeFns().utility(
        w.exclude ? "Exclude" : "Extract",
        [read, w.over],
        at,
        [{ ...at }, { ...at }],
      );
      this.host.tables.typing.standsFor(w.back, kept);
    }
  }
  typingOf(this: Mut<this>): Mut<Typing> {
    return this.host.tables.typing;
  }
  private typeFns(this: Mut<this>): TypeFunctions<Resolver<H>> {
    return new TypeFunctions(this);
  }
  // A new sight for `body`, written in the body whose sight is `outer`, with one scope open.
  openSight(this: Mut<this>, body: BodyId, outer: usize | undefined): usize {
    this.host.resolverState.sights.push({ body, scopes: [new Map()], outer });
    return this.host.resolverState.sights.length - 1;
  }
  // The sight a body's signature is resolved in: its parameters' names, where written inside it.
  signatureSight(this: Mut<this>, body: BodyId): usize {
    const known = this.host.resolverState.signatures.get(body);
    if (known !== undefined) return known;
    const made = this.openSight(body, undefined);
    this.host.resolverState.signatures.set(body, made);
    return made;
  }
  setSight(this: Mut<this>, names: usize | undefined) {
    this.host.resolverState.sight = names;
  }
  // Whether a name is a local or parameter in sight of a type written at `at`: in a scope or the
  // parameters of a body the type is written in, or of one around it.
  inSight(name: string, at: Ref<Span>): boolean {
    let i = this.host.resolverState.sight;
    while (i !== undefined) {
      const s: Ref<Sight> = this.host.resolverState.sights[i]!;
      const f = this.host.tables.arenas.bodyOf(s.body);
      if (!(at.start >= f.start && at.end <= f.end)) return false;
      for (const scope of s.scopes) if (scope.has(name)) return true;
      for (const p of f.params)
        if (p.pattern.kind === "ident" && p.pattern.name === name) return true;
      i = s.outer;
    }
    return false;
  }
  // The local a name is in a scope in sight of a type written at `at`, before any parameter of
  // the same name; undefined for a parameter, or a name no body declares.
  localInSight(name: string, at: Ref<Span>): LocalId | undefined {
    let i = this.host.resolverState.sight;
    while (i !== undefined) {
      const s: Ref<Sight> = this.host.resolverState.sights[i]!;
      const f = this.host.tables.arenas.bodyOf(s.body);
      if (!(at.start >= f.start && at.end <= f.end)) return undefined;
      for (let k = s.scopes.length; k > 0; k--) {
        const found = s.scopes[k - 1]!.get(name);
        if (found !== undefined) return found;
      }
      for (const p of f.params)
        if (p.pattern.kind === "ident" && p.pattern.name === name)
          return undefined;
      i = s.outer;
    }
    return undefined;
  }
  /** @throws {CompileError} */
  withSight<T>(this: Mut<this>, names: usize | undefined, f: InScope<T>): T {
    const outer = this.enterSight(names);
    try {
      return f();
    } finally {
      this.host.resolverState.sight = outer;
    }
  }
  // Resolves in the sight `names`, giving the sight it replaces, which is put back after.
  enterSight(this: Mut<this>, names: usize | undefined): usize | undefined {
    const outer = this.host.resolverState.sight;
    this.host.resolverState.sight = names;
    return outer;
  }
  // The instance of a generic interface for other type arguments.
  /** @throws {CompileError} */
  interfaceInstance(this: Mut<this>, t: InterfaceType, args: Type[]) {
    const name = this.host.tables.typing.rec(t).generic!.name;
    const found = this.host.decls.interfaces.get(name);
    if (found !== undefined) {
      const made = this.madeInterface(found, args);
      if (made !== undefined) return made;
      const named = cloneInterface(found);
      return this.interfaceOf(named, args, named);
    }
    // An inline interface is made while resolving, so it is read from a copy.
    const made = this.madeInterface(
      this.host.resolverState.inline.get(name)!,
      args,
    );
    if (made !== undefined) return this.sameShape(made);
    const written = cloneInterface(this.host.resolverState.inline.get(name)!);
    const inline = this.interfaceOf(written, args, written);
    return this.sameShape(inline);
  }
  // The type an alias already made with these arguments, read before its declaration is copied.
  private madeAlias(name: string, args: Ref<Type[]>): Type | undefined {
    const a = this.host.decls.aliases.get(name);
    if (a === undefined || a.typeParams.length !== args.length)
      return undefined;
    let keys: string[] = [];
    for (const x of args) keys.push(this.host.tables.typing.keyId(x));
    return this.resolvedAs(`${a.name}<${keys.join(",")}>`);
  }
  // The type an alias instance was given, unless it held a type that has been made since.
  private resolvedAs(key: string): Type | undefined {
    const waits = this.host.resolverState.unfinished.get(key);
    if (
      waits !== undefined &&
      waits.some((t) => this.host.tables.typing.unfold(t) !== "never")
    )
      return undefined;
    return this.host.resolverState.resolved.get(key);
  }
  // The instance of an interface already made with these arguments, read before it is copied.
  private madeInterface(
    i: Ref<Interface>,
    args: Ref<Type[]>,
  ): InterfaceType | undefined {
    if (i.typeParams.length !== args.length) return undefined;
    const owner = i.jsSource !== undefined ? i.jsSource.id : i.id;
    let keys: string[] = [];
    for (const a of args) keys.push(this.host.tables.typing.keyId(a));
    const byArgs = this.host.resolverState.traits.get(owner);
    return byArgs === undefined ? undefined : byArgs.get(keys.join(","));
  }
  // A recursive alias's type made again with other type arguments.
  /** @throws {CompileError} */
  remakeRecursive(
    this: Mut<this>,
    t: RecursiveType,
    args: Type[],
  ): RecursiveType {
    const name = this.host.resolverState.recursiveAliases.get(t);
    if (name === undefined) return t;
    let keys: string[] = [];
    for (const x of args) keys.push(this.host.tables.typing.keyId(x));
    const key = `${name}<${keys.join(",")}>`;
    let of = this.madeAlias(name, args);
    if (of === undefined) {
      const a = cloneTypeAlias(this.host.decls.aliases.get(name)!);
      of = this.aliasType(a, args, a);
    }
    let back = this.host.resolverState.recursives.get(key);
    if (back === undefined) {
      let shown: string[] = [];
      for (const x of args) shown.push(this.host.tables.typing.show(x));
      let given: Type[] = [];
      for (const x of args) given.push(x);
      const made = this.host.tables.typing.recursiveType(
        `${name}<${shown.join(", ")}>`,
        given,
      );
      this.host.resolverState.recursives.set(key, made);
      this.host.tables.typing.standsFor(made, of);
      this.host.resolverState.recursiveAliases.set(made, name);
      back = made;
    }
    this.host.tables.typing.noteRecursiveInstance(name, key, back);
    this.remakeLowered(back, args);
    return back;
  }

  // A recursive type remade from type arguments with their brands lowered, and fully lowered,
  // when either differs, so lowering finds those instances made.
  /** @throws {CompileError} */
  remakeLowered(this: Mut<this>, back: RecursiveType, args: Ref<Type[]>) {
    let branded: Type[] = [];
    let changed = false;
    for (const x of args) {
      const lowered = this.host.tables.typing.lowerKeepingBrands(x);
      if (lowered !== x) changed = true;
      branded.push(lowered);
    }
    if (changed) this.remakeRecursive(back, branded);
    let lowered: Type[] = [];
    changed = false;
    for (const x of args) {
      const l = this.host.tables.typing.lower(x);
      if (l !== x) changed = true;
      lowered.push(l);
    }
    if (changed) this.remakeRecursive(back, lowered);
  }

  // Resolves every alias and interface once, so a mistake in one is reported even when nothing
  // uses it. Run once classes are linked, since an alias may read a class's fields.
  /** @throws {CompileError} */
  validate(this: Mut<this>) {
    let aliases: string[] = [];
    for (const name of this.host.decls.aliases.keys()) aliases.push(name);
    for (const name of aliases) {
      const a = cloneTypeAlias(this.host.decls.aliases.get(name)!);
      const scope = placeholders(
        this.host,
        a.typeParams,
        undefined,
        undefined,
        true,
      );
      let aliasRoots: AnyNode[] = [{ of: "typeNode", node: a.type }];
      checkVariance(a.typeParams, aliasRoots);
      let args: Type[] = [];
      for (const t of scope.values()) args.push(t);
      if (a.typeParams.length > 0) this.host.resolverState.deferring++;
      try {
        this.aliasType(a, args, a);
      } finally {
        if (a.typeParams.length > 0) this.host.resolverState.deferring--;
      }
    }
    // A generic interface is checked once with placeholders for its parameters.
    let interfaces: string[] = [];
    for (const name of this.host.decls.interfaces.keys()) interfaces.push(name);
    for (const name of interfaces) {
      const i = cloneInterface(this.host.decls.interfaces.get(name)!);
      let args: Type[] = [];
      const scope = placeholders(
        this.host,
        i.typeParams,
        undefined,
        undefined,
        true,
      );
      const extraParams = this.host.decls.mergedTypeParams.get(name);
      if (extraParams !== undefined) {
        let copies: TypeParam[][] = [];
        for (const entry of extraParams)
          copies.push(entry.map((p) => cloneTypeParam(p)));
        let scopeCopy = new Map<string, Type>();
        for (const [k, v] of scope) scopeCopy.set(k, v);
        const outer = this.enterScope(scopeCopy);
        try {
          for (const otherParams of copies) {
            for (let k: usize = 0; k < i.typeParams.length; k++) {
              const p1: Ref<TypeParam> = i.typeParams[k]!;
              const p2: Ref<TypeParam> = otherParams[k]!;
              if (p1.constraint !== undefined && p2.constraint !== undefined) {
                const c1 = this.resolveType(p1.constraint!);
                const c2 = this.resolveType(p2.constraint!);
                if (!same(this.host.tables.typing, c1, c2)) {
                  throw catalogued(
                    "E0402",
                    "resolve.interfaceMergeTypeParamConstraint",
                    [
                      name,
                      p1.name,
                      this.host.tables.typing.show(c1),
                      this.host.tables.typing.show(c2),
                    ],
                    p2.start,
                    p2.end,
                  );
                }
              }
              if (p1.default !== undefined && p2.default !== undefined) {
                const d1 = this.resolveType(p1.default!);
                const d2 = this.resolveType(p2.default!);
                if (!same(this.host.tables.typing, d1, d2)) {
                  throw catalogued(
                    "E0402",
                    "resolve.interfaceMergeTypeParamDefault",
                    [
                      name,
                      p1.name,
                      this.host.tables.typing.show(d1),
                      this.host.tables.typing.show(d2),
                    ],
                    p2.start,
                    p2.end,
                  );
                }
              }
            }
          }
        } finally {
          this.host.resolverState.scope = outer;
        }
      }
      let roots: AnyNode[] = [];
      for (const m of i.members) roots.push({ of: "typeMember", node: m });
      for (const t of i.extends) roots.push({ of: "typeNode", node: t });
      checkVariance(i.typeParams, roots);
      for (const t of scope.values()) args.push(t);
      this.interfaceOf(i, args, i);
    }
  }

  // A data-carrying enum made with these type arguments: a variant per member, its payload
  // types resolved with the type parameters bound, and the enum as their union. An enum
  // holding itself would be infinitely large.
  /** @throws {CompileError} */
  enumInstance(
    this: Mut<this>,
    enumName: string,
    given: Ref<Type[]>,
    at: Ref<Span>,
  ): EnumInstance {
    for (const a of given) unboxedClosure(this.host.tables.typing, a, at);
    let args: Type[] = [];
    for (const t of given) args.push(this.host.tables.typing.heldArgument(t));
    const declared = this.host.enums.get(enumName)!.data!;
    const data = {
      id: declared.id,
      name: declared.name,
      params: copyStrings(declared.params),
    };
    if (args.length !== data.params.length) {
      const n = data.params.length;
      throw catalogued(
        "E0707",
        n === 1 ? "expr.enumOneTypeArg" : "expr.enumTypeArgs",
        [data.name, `${n}`],
        at.start,
        at.end,
      );
    }
    let keys: string[] = [];
    for (const t of args) keys.push(this.host.tables.typing.keyId(t));
    const key = keys.join(",");
    const made = this.host.resolverState.enumInstances.get(`${data.id} ${key}`);
    if (made !== undefined) return copyInstance(made);
    let shownArgs: string[] = [];
    for (const t of args) shownArgs.push(this.host.tables.typing.show(t));
    const shown =
      args.length > 0 ? `${data.name}<${shownArgs.join(", ")}>` : data.name;
    // Met again while its members are made, it holds itself there, in a block.
    if (this.host.resolverState.making.get(data.id) === key) {
      const known = this.host.resolverState.enumBlocks.get(`${data.id} ${key}`);
      if (known !== undefined)
        return { type: known, variants: new Map<string, VariantType>() };
      const back = this.host.tables.typing.recursiveType(shown, args);
      this.host.resolverState.enumBlocks.set(`${data.id} ${key}`, back);
      return { type: back, variants: new Map<string, VariantType>() };
    }
    if (this.host.resolverState.making.has(data.id))
      throw catalogued(
        "E0707",
        "resolve.enumHoldsItself",
        [data.name],
        at.start,
        at.end,
      );
    this.host.resolverState.making.set(data.id, key);
    let instance: EnumInstance;
    try {
      let bindings = new Map<string, Type>();
      for (let i: usize = 0; i < data.params.length; i++)
        bindings.set(data.params[i]!, args[i]!);
      let variants = new Map<string, VariantType>();
      const outer = this.enterScope(bindings);
      try {
        let members: EnumMember[] = [];
        const written = this.host.enums.get(enumName)!.data!;
        if (written.hash) this.host.tables.typing.hashEnum(data.id);
        for (const m of written.members) members.push(cloneEnumMember(m));
        let position: usize = 0;
        for (const m of members) {
          const payload = this.payloadOf(m, args, at);
          let given: Type[] = [];
          for (const a of args) given.push(a);
          variants.set(
            m.name,
            this.host.tables.typing.variantType(
              data.name,
              data.id,
              m.name,
              given,
              payload,
              position,
            ),
          );
          position++;
        }
      } finally {
        this.host.resolverState.scope = outer;
      }
      let made: Type[] = [];
      for (const v of variants.values()) made.push(v);
      const type = this.host.tables.typing.unionType(made, shown);
      for (const v of variants.values()) {
        let r = this.host.tables.typing.rec(v);
        r.of = type;
        this.host.tables.typing.setRec(v, r);
      }
      const back = this.host.resolverState.enumBlocks.get(`${data.id} ${key}`);
      const union = this.recOf(type);
      if (back !== undefined && union?.kind === "union") {
        this.host.tables.typing.standsFor(back, type);
        this.host.tables.typing.holdsBlock(type as UnionType, back);
      }
      instance = { type, variants };
      this.host.resolverState.enumInstances.set(
        `${data.id} ${key}`,
        copyInstance(instance),
      );
    } finally {
      this.host.resolverState.making.delete(data.id);
    }
    // Lowering reads the instance made from the lowered arguments, made once this one is done.
    let lowered: Type[] = [];
    let changed = false;
    for (const a of args) {
      const l = this.host.tables.typing.lower(a);
      if (l !== a) changed = true;
      lowered.push(l);
    }
    if (changed) this.enumInstance(enumName, lowered, at);
    return instance;
  }

  // The types of an enum member's payload, resolved with the enum's type parameters in scope.
  /** @throws {CompileError} */
  private payloadOf(
    this: Mut<this>,
    m: Ref<DataEnum["members"][usize]>,
    args: Ref<Type[]>,
    at: Ref<Span>,
  ): Type[] {
    let out: Type[] = [];
    if (m.payload === undefined) return out;
    for (const t of m.payload) {
      const resolved = this.resolveType(t);
      const type = storable(this.host.tables.typing, resolved, spanOf(t));
      // A held reference would need its enum tracked as a borrower.
      // Said where the enum is used when its type argument brought the reference.
      if (this.host.tables.typing.holdsRef(type)) {
        let given = false;
        for (const a of args)
          if (this.host.tables.typing.holdsRef(a)) given = true;
        throw unsupported(
          "unsupported.enumMembersHoldingReferences",
          given ? at : t,
        );
      }
      out.push(type);
    }
    return out;
  }

  // A type resolved with `scope`, or no type parameters, in scope.
  /** @throws {CompileError} */
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type {
    let bindings = new Map<string, Type>();
    if (scope !== undefined) for (const [n, x] of scope) bindings.set(n, x);
    const outer = this.enterScope(bindings);
    try {
      return this.resolveType(t);
    } finally {
      this.host.resolverState.scope = outer;
    }
  }

  /** @throws {CompileError} */
  withScope<T>(this: Mut<this>, bindings: Map<string, Type>, f: InScope<T>): T {
    const outer = this.enterScope(bindings);
    try {
      return f();
    } finally {
      this.host.resolverState.scope = outer;
    }
  }
  // Puts `bindings` in scope, giving a copy of the scope they replace, which is put back after.
  enterScope(this: Mut<this>, bindings: Map<string, Type>): Map<string, Type> {
    const outer = this.scopeCopy();
    this.host.resolverState.scope = bindings;
    return outer;
  }
  // The scope there, with `extra` added over it.
  scopeAnd(extra: Ref<Map<string, Type>>): Map<string, Type> {
    let out = this.scopeCopy();
    for (const [name, t] of extra) out.set(name, t);
    return out;
  }
  // A type written where its declaration is, with only top-level names in sight and `bindings`
  // in scope.
  /** @throws {CompileError} */
  resolveDeclared(
    this: Mut<this>,
    bindings: Ref<Map<string, Type>>,
    t: Ref<TypeNode>,
  ): Type {
    const outer = this.enterSight(undefined);
    try {
      return this.resolveIn(bindings, t);
    } finally {
      this.host.resolverState.sight = outer;
    }
  }
  // The type parameters in scope, and what each stands for, copied.
  scopeCopy(): Map<string, Type> {
    let out = new Map<string, Type>();
    for (const [name, t] of this.host.resolverState.scope) out.set(name, t);
    return out;
  }

  // TypeScript's strict mode has no implicit `any`, and Fish has no `any` at all. Only a
  // constructor's parameters may carry modifiers, which make them parameter properties.
  /** @throws {CompileError} */
  paramType(this: Mut<this>, p: Ref<Param>, property = false): Type {
    const name = paramName(p);
    if (p.decorators.length > 0) throw unsupported("unsupported.decorators", p);
    if (p.modifiers.length > 0 && !property)
      throw unsupported("unsupported.parameterProperties", p);
    if (name === "this") throw unsupported("unsupported.thisParameters", p);
    // A comptime parameter keeps its default, which each call leaving it out is given in its place.
    if (p.default !== undefined && !p.comptime)
      throw unsupported("unsupported.defaultParameterValues", p);
    if (p.type === undefined)
      throw catalogued(
        "E0104",
        "resolve.paramImplicitAny",
        [name],
        p.start,
        p.end,
      );
    // A parameter with a default is optional to callers, and holds its declared type in the body.
    const lowered = this.host.tables.defaulted.get(p);
    if (lowered !== undefined) {
      const declared = this.resolveType(p.type!);
      const low = this.host.tables.typing.lower(declared);
      const kind = this.kindOf(low);
      if (
        kind !== undefined &&
        [
          "function",
          "closure",
          "dyn",
          "interface",
          "param",
          "ref",
          "future",
          "generator",
          "handle",
        ].includes(kind)
      ) {
        throw catalogued(
          "E0801",
          "resolve.defaultParamType",
          [this.host.tables.typing.show(declared)],
          p.start,
          p.end,
        );
      }
      if (holdsNull(this.host.tables.typing, declared) && !lowered.empty)
        throw catalogued(
          "E0801",
          "resolve.nullableDefault",
          [lowered.name],
          p.start,
          p.end,
        );
      this.host.tables.declaredTypes.set(cloneParam(p), declared);
    }
    // A call may leave out an optional parameter, which is then empty.
    let type: Type;
    if (p.optional) {
      const member = this.unionMember(p.type);
      type = this.host.tables.typing.unionType([member, "null"]);
    } else type = this.resolveType(p.type!);
    const r = this.recOf(type);
    if (p.rest && !isRestParamType(this.host.tables.typing, type))
      throw catalogued(
        "E0408",
        "resolve.restParamArray",
        [name, this.host.tables.typing.show(type)],
        p.type.start,
        p.type.end,
      );
    // A comptime parameter makes an instance per value, so its type is one whose values compare.

    // A tag's strings, `TemplateStringsArray`, are an array of strings.
    const strings = r?.kind === "array" && r.element === "string";
    if (
      p.comptime &&
      (p.optional || !(keyed(this.host.tables.typing, type) || strings))
    )
      throw catalogued(
        "E1102",
        "resolve.comptimeParamType",
        [this.host.tables.typing.show(type)],
        p.type.start,
        p.type.end,
      );
    return type;
  }

  // A function value is one compiled function, so a function it is given is a stored callable,
  // as in `(resolve: (value: T) => void) => void`.
  /** @throws {CompileError} */
  private callbackParam(this: Mut<this>, p: Ref<Param>): Type {
    const t = this.paramType(p);
    const r = this.recOf(t);
    return r?.kind === "function" && r.generic === undefined
      ? this.host.tables.typing.stored(t)
      : t;
  }

  // A function that a function type or an interface's method gives back is a stored callable too,
  // as one a declared function returns is.
  /** @throws {CompileError} */
  private givenBack(this: Mut<this>, node: Ref<TypeNode>): Type {
    const t = this.resolveType(node);
    const r = this.recOf(t);
    return r?.kind === "function" && r.generic === undefined
      ? this.host.tables.typing.stored(t)
      : t;
  }

  // What a function type's `throws` clause names, as a declared function's may name.
  /** @throws {CompileError} */
  private thrownBy(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "function" }>>,
  ): Type | undefined {
    if (t.throws === undefined) return undefined;
    const thrown: Ref<TypeNode> = t.throws;
    const named = this.resolveType(t.throws!);
    const error = this.host.tables.typing.stored(named);
    if (this.host.tables.typing.isNever(error)) return undefined;
    if (error === "void")
      throw catalogued(
        "E0118",
        "check.throwsVoid",
        [],
        thrown.start,
        thrown.end,
      );
    if (this.host.tables.typing.holdsRef(error))
      throw unsupported("unsupported.errorsHoldingReferences", thrown);
    return error;
  }

  // An array of an element type. Arrays of functions, which would need their calls boxed,
  // aren't supported yet.
  /** @throws {CompileError} */
  private array(this: Mut<this>, element: Type, at: Ref<TypeNode>): Type {
    const e = this.recOf(element);
    if (e?.kind === "closure")
      throw unsupported("unsupported.arraysFunctions", at);
    if (e?.kind === "function" && e.generic !== undefined)
      throw catalogued(
        "E0115",
        "resolve.arrayGenericFunction",
        [],
        at.start,
        at.end,
      );
    if (e?.kind === "function") {
      const stored = this.host.tables.typing.stored(element);
      return this.host.tables.typing.arrayType(stored);
    }
    if (e?.kind === "interface") {
      const stored = this.host.tables.typing.stored(element);
      if (stored !== element) return this.host.tables.typing.arrayType(stored);
    }
    // An interface describes values of many types, each laid out its own way, so an array of
    // them has no one element size.
    if (e?.kind === "interface") {
      throw catalogued(
        "E0115",
        "resolve.arrayInterface",
        [e.name],
        at.start,
        at.end,
      );
    }
    return this.host.tables.typing.arrayType(element);
  }

  // `FixedArray<T, N>`: N elements of T held inline, N a number written in place.
  /** @throws {CompileError} */
  private fixedArray(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "ref" }>>,
  ): Type {
    if (t.args.length !== 2)
      throw catalogued("E0116", "resolve.fixedArrayArgs", [], t.start, t.end);
    const of: Ref<TypeNode> = t.args[0]!;
    const n: Ref<TypeNode> = t.args[1]!;
    if (n.kind === "literal" && n.value.kind === "unary" && n.value.op === "-")
      throw catalogued(
        "E0116",
        "resolve.fixedArrayNegative",
        [],
        n.start,
        n.end,
      );
    const size =
      n.kind === "literal" && n.value.kind === "int"
        ? n.value.value
        : undefined;
    if (size === undefined)
      throw catalogued("E0116", "resolve.fixedArrayLength", [], n.start, n.end);
    const resolved = this.resolveType(of);
    const element = storable(this.host.tables.typing, resolved, spanOf(of));
    // A fixed array copies when its elements do, and a copy of a mutable reference would be a second one.
    if (this.host.tables.typing.holdsMut(element))
      throw unsupported("unsupported.fixedArraysMutableReferences", spanOf(of));
    // Its elements live where it does, often the stack, so all of them together are limited.
    if (size * BigInt(byteSize(this.host.tables.typing, element)) > 65536n)
      throw catalogued(
        "E0116",
        "resolve.fixedArrayTooLarge",
        [],
        n.start,
        n.end,
      );
    const e = this.recOf(element);
    if (e?.kind === "interface")
      throw catalogued(
        "E0115",
        "resolve.fixedArrayInterface",
        [e.name],
        of.start,
        of.end,
      );
    return this.host.tables.typing.fixedType(
      element,
      parseInt(size.toString())! as usize,
    );
  }

  // A type made while checking a generic body's definition, with each placeholder it names
  // swapped for what the instance being checked binds it to.
  /** @throws {CompileError} */
  typeHere(this: Mut<this>, made: Type): Type {
    let swap = new TypeMap<Type, Type>();
    for (const u of this.host.tables.typing.partsOf(made, true)) {
      const r = this.recOf(u);
      const bound =
        r?.kind === "param"
          ? this.host.resolverState.scope.get(r.name)
          : undefined;
      if (bound !== undefined && bound !== u) swap.set(u, bound);
    }
    return swap.size > 0 ? this.host.replaced(made, swap) : made;
  }

  /** @throws {CompileError} */
  resolveType(this: Mut<this>, t: Ref<TypeNode>): Type {
    const preset = this.host.tables.presetTypes.get(t);
    if (preset !== undefined) return this.typeHere(preset);
    // `readonly T[]` is a shared borrow of an array.
    if (
      t.kind === "operator" &&
      t.op === "readonly" &&
      t.type.kind === "array"
    ) {
      const element = this.resolveType(t.type.element);
      const array = this.host.tables.typing.arrayType(element);
      return this.host.tables.typing.refType(array, false);
    }
    // `readonly [A, B]` is the tuple with its positions read-only, a value like any tuple.
    if (
      t.kind === "operator" &&
      t.op === "readonly" &&
      t.type.kind === "tuple"
    ) {
      const tuple = this.resolveType(t.type) as ObjectType;
      return this.host.tables.typing.readonlyOf(tuple);
    }
    if (t.kind === "operator" && t.op === "keyof") {
      const of = this.resolveType(t.type);
      return this.typeFns().keyofType(of, spanOf(t));
    }
    if (
      t.kind === "operator" &&
      t.op === "unique" &&
      t.type.kind === "ref" &&
      t.type.name === "symbol" &&
      t.type.args.length === 0
    )
      return "symbol";
    if (t.kind === "operator")
      throw unsupported("unsupported.operatorTypes", t, [t.op]);
    if (t.kind === "indexed") {
      const object = this.resolveType(t.object);
      const index = this.resolveType(t.index);
      return this.typeFns().indexedType(
        object,
        index,
        spanOf(t),
        spanOf(t.index),
      );
    }
    if (t.kind === "conditional") return this.conditional(t);
    if (t.kind === "mapped") return this.mapped(t);
    if (t.kind === "template") {
      let holes: Type[] = [];
      let holeAt: Span[] = [];
      for (const hole of t.types) {
        holes.push(this.resolveType(hole));
        holeAt.push(spanOf(hole));
      }
      const held = standIn(
        this.host.tables.typing,
        holes,
        "a template literal type",
        spanOf(t),
        false,
        this.host.resolverState.deferring > 0,
      );
      if (held !== undefined) return held;
      return this.typeFns().templateType(t.quasis, holes, spanOf(t), holeAt);
    }
    if (t.kind === "infer")
      throw catalogued(
        "E0114",
        "resolve.inferOutside",
        [t.name],
        t.start,
        t.end,
      );
    if (t.kind === "function") {
      if (t.construct && (t.abstract || t.typeParams.length > 0))
        throw unsupported(
          t.abstract
            ? "unsupported.abstractConstructorTypes"
            : "unsupported.genericConstructorTypes",
          t,
        );
      const rest = restLast(t.params);
      if (rest && t.typeParams.length > 0)
        throw unsupported(
          "unsupported.restParametersInGenericFunctionTypes",
          t.params[t.params.length - 1]!,
        );
      // A generic one is shown and compared with its own parameters standing for themselves.
      if (t.typeParams.length > 0) {
        if (t.throws !== undefined)
          throw unsupported("unsupported.genericFunctionTypesThrow", t.throws);
        const around = this.scopeCopy();
        const own = placeholders(
          this.host,
          t.typeParams,
          scopes(around, new Map<string, Type>()),
          undefined,
        );
        const outer = this.enterScope(scopes(around, own));
        let fn: FunctionType;
        try {
          let names: string[] = [];
          let params: Type[] = [];
          for (const p of t.params) names.push(signatureName(p));
          for (const p of t.params) params.push(this.callbackParam(p));
          const returns = this.givenBack(t.returns);
          fn = this.host.tables.typing.functionType(names, params, returns);
        } finally {
          this.host.resolverState.scope = outer;
        }
        let typeNames: string[] = [];
        for (const p of t.typeParams) typeNames.push(p.name);
        let typeParams: TypeParam[] = [];
        for (const p of t.typeParams) typeParams.push(cloneTypeParam(p));
        let written: Param[] = [];
        for (const p of t.params) written.push(cloneParam(p));
        const node: FamilyNode = {
          typeParams,
          params: written,
          returns: cloneTypeNode(t.returns),
        };
        let ownTypes: Type[] = [];
        for (const x of own.values()) ownTypes.push(x);
        let r = this.host.tables.typing.rec(fn);
        r.generic = { names: typeNames, node, scope: around, own: ownTypes };
        this.host.tables.typing.setRec(fn, r);
        return fn;
      }
      const returns = this.givenBack(t.returns);
      let names: string[] = [];
      for (const p of t.params) names.push(signatureName(p));
      let params: Type[] = [];
      for (const p of t.params) params.push(this.callbackParam(p));
      const expanded = this.host.tables.typing.expandFunctionRest(
        names,
        params,
        rest,
      );
      const thrown = this.thrownBy(t);
      // An async function's error comes at the `await`, with its future, not from the call: the
      // Promise it gives carries it.
      const gives = this.host.tables.typing.promiseElement(returns);
      const promise =
        thrown !== undefined && gives !== undefined
          ? this.host.tables.typing.promiseInterface(gives, thrown)
          : undefined;
      const fn =
        promise !== undefined
          ? this.host.tables.typing.functionType(
              expanded.names,
              expanded.params,
              promise,
              undefined,
              expanded.rest,
              t.construct,
            )
          : this.host.tables.typing.functionType(
              expanded.names,
              expanded.params,
              returns,
              thrown,
              expanded.rest,
              t.construct,
            );
      return fn;
    }
    if (t.kind === "object") {
      const index = t.members.find((m) => m.kind === "index");
      if (index?.kind === "index")
        return this.dictionary(index, t.members.length);
      if (t.members.some((m) => m.kind === "method"))
        return this.inlineTrait(t);
      let members: Field[] = [];
      let at: Span[] = [];
      for (const m of t.members) {
        members.push(this.member(m));
        at.push({ start: m.start, end: m.end });
      }
      return this.host.tables.typing.objectType(fields(members, at), true);
    }
    if (t.kind === "literal") return this.literal(t.value);
    if (t.kind === "union") return this.union(t.types);
    if (t.kind === "intersection") return this.intersection(t.types);
    if (t.kind === "array") {
      const element = this.resolveType(t.element);
      return this.array(element, t);
    }
    if (t.kind === "tuple") {
      let flat: FlatTupleItem[] = [];
      let deferred: ParamType | undefined = undefined;
      for (let k: usize = 0; k < t.elements.length; k++) {
        const e: Ref<TupleElement> = t.elements[k]!;
        if (!e.rest) {
          const element = this.resolveType(e.type);
          const held = storable(this.host.tables.typing, element, e);
          flat.push({
            kind: "elem",
            type: e.optional
              ? this.host.tables.typing.unionType([held, "null"])
              : held,
            optional: e.optional,
            start: e.start,
            end: e.end,
          });
          continue;
        }
        const many = this.resolveType(e.type);
        const mr = this.recOf(many);
        if (
          mr?.kind === "param" &&
          (mr.concrete === undefined || mr.within === true)
        ) {
          if (this.host.resolverState.deferring > 0) {
            if (deferred === undefined) deferred = many as ParamType;
            continue;
          }
          throw catalogued(
            "E0114",
            "typefns.typeParamNotYet",
            ["tuple spread", mr.name],
            e.start,
            e.end,
          );
        }
        const lowered = this.host.tables.typing.lowerKeepingBrands(many);
        if (this.host.tables.typing.isTuple(lowered)) {
          const xt = lowered as ObjectType;
          const xr = this.host.tables.typing.rec(xt);
          const xElems = this.host.tables.typing.elementsOf(xt);
          const xReq = xr.required ?? xElems.length;
          for (let j: usize = 0; j < xElems.length; j++) {
            flat.push({
              kind: "elem",
              type: xElems[j]!,
              optional: j >= xReq,
              start: e.start,
              end: e.end,
            });
          }
          if (xr.rest !== undefined) {
            flat.push({
              kind: "rest",
              element: xr.rest,
              start: e.start,
              end: e.end,
            });
          }
          for (const tailElem of this.host.tables.typing.tailOf(xt)) {
            flat.push({
              kind: "elem",
              type: tailElem,
              optional: false,
              start: e.start,
              end: e.end,
            });
          }
          continue;
        }
        const m = this.recOf(lowered);
        if (m?.kind === "array") {
          flat.push({
            kind: "rest",
            element: m.element,
            start: e.start,
            end: e.end,
          });
          continue;
        }
        if (m?.kind === "ref" && !m.mutable) {
          const inner = this.recOf(m.to);
          if (inner?.kind === "array") {
            flat.push({
              kind: "rest",
              element: inner.element,
              start: e.start,
              end: e.end,
            });
            continue;
          }
        }
        throw catalogued(
          "E0117",
          "resolve.tupleRestArray",
          [this.host.tables.typing.show(many)],
          e.start,
          e.end,
        );
      }
      if (deferred !== undefined) return deferred;
      let rest: usize | undefined = undefined;
      for (let k: usize = 0; k < flat.length; k++)
        if (rest === undefined && flat[k]!.kind === "rest") rest = k;
      for (
        let k: usize = (rest ?? flat.length) + 1;
        k < flat.length;
        k++
      ) {
        const late: Ref<FlatTupleItem> = flat[k]!;
        if (late.kind === "rest")
          throw catalogued(
            "E0117",
            "resolve.tupleTwoRests",
            [],
            late.start,
            late.end,
          );
        if (late.optional)
          throw catalogued(
            "E0117",
            "resolve.tupleOptionalAfterRest",
            [],
            late.start,
            late.end,
          );
      }
      const fixed: usize = rest === undefined ? flat.length : rest;
      let required: usize | undefined = undefined;
      for (let k: usize = 0; k < fixed; k++) {
        const item: Ref<FlatTupleItem> = flat[k]!;
        if (required === undefined && item.kind === "elem" && item.optional)
          required = k;
      }
      if (required !== undefined) {
        for (let k: usize = required; k < fixed; k++) {
          const late: Ref<FlatTupleItem> = flat[k]!;
          if (late.kind === "elem" && !late.optional)
            throw catalogued(
              "E0117",
              "resolve.tupleRequiredAfterOptional",
              [],
              late.start,
              late.end,
            );
        }
      }
      if (rest !== undefined && required !== undefined) {
        const at: Ref<FlatTupleItem> = flat[rest]!;
        throw unsupported("unsupported.tupleTypesWithBothOptionalAnd", {
          start: at.start,
          end: at.end,
        });
      }
      let restOf: Type | undefined = undefined;
      if (rest !== undefined) {
        const restItem: Ref<FlatTupleItem> = flat[rest]!;
        if (restItem.kind === "rest") restOf = restItem.element;
      }
      let elements: Type[] = [];
      for (let k: usize = 0; k < fixed; k++) {
        const item: Ref<FlatTupleItem> = flat[k]!;
        if (item.kind === "elem") elements.push(item.type);
      }
      // The elements after a rest, as in `[A, ...B[], C]`, are counted from the end.
      let tail: Type[] = [];
      for (
        let k: usize = (rest ?? flat.length) + 1;
        k < flat.length;
        k++
      ) {
        const item: Ref<FlatTupleItem> = flat[k]!;
        if (item.kind === "elem") tail.push(item.type);
      }
      const count = elements.length;
      return this.host.tables.typing.tupleType(
        elements,
        required ?? count,
        restOf,
        false,
        tail,
      );
    }
    // `typeof x`: a variable's type, the one in sight first, else a top-level function's or const's.
    if (t.kind === "query") {
      if (
        t.target.kind !== "ref" ||
        t.target.args.length > 0 ||
        t.target.name.includes(".")
      )
        throw unsupported("unsupported.typeofTypesOtherThanVariableTop", t);
      const local = this.localInSight(t.target.name, t);
      if (local !== undefined)
        return this.host.tables.typing.widenLet(
          this.host.tables.arenas.localOf(local).type,
        );
      const shadowed = this.inSight(t.target.name, t);
      return this.host.valueType(t.target.name, spanOf(t), shadowed);
    }
    if (t.kind !== "ref") throw unsupported(typeForm(t.kind)!, t);
    const bound = this.host.resolverState.scope.get(t.name);
    if (bound !== undefined && t.args.length === 0) return bound;
    if (
      INTEGER_NAMES.includes(t.name) ||
      [
        "boolean",
        "void",
        "number",
        "f32",
        "f64",
        "string",
        "bigint",
        "symbol",
      ].includes(t.name)
    ) {
      if (t.args.length > 0)
        throw catalogued(
          "E0106",
          "resolve.notGeneric",
          [t.name],
          t.start,
          t.end,
        );
      // `number` is JavaScript's 64-bit float.
      return primitiveNamed(t.name);
    }
    if (t.name === "Array" && t.args.length === 1) {
      const element = this.resolveType(t.args[0]!);
      return this.array(element, t);
    }
    if (t.name === "FixedArray") return this.fixedArray(t);
    const simd = simdTypeNamed(this.host.tables.typing, t.name);
    if (simd !== undefined) {
      if (t.args.length > 0)
        throw catalogued(
          "E0106",
          "resolve.notGeneric",
          [t.name],
          t.start,
          t.end,
        );
      return simd;
    }
    // `ReadonlyArray<T>` is `readonly T[]`, a shared borrow of an array.
    if (t.name === "ReadonlyArray") {
      if (t.args.length !== 1)
        throw catalogued(
          "E0116",
          "resolve.readonlyArrayArgs",
          [],
          t.start,
          t.end,
        );
      const element = this.resolveType(t.args[0]!);
      const array = this.array(element, t);
      return this.host.tables.typing.refType(array, false);
    }
    if (t.name === "Array")
      throw unsupported("unsupported.arrayWithoutOneTypeArgument", t);
    if (t.name === "Ref" || t.name === "Mut") return this.reference(t);
    if (t.name === "never" && t.args.length === 0) return "never";
    if (t.name === "unknown" && t.args.length === 0)
      return this.host.tables.typing.unknownType();
    if (t.name === "null" || t.name === "undefined") {
      if (t.args.length > 0)
        throw catalogued(
          "E0106",
          "resolve.notGeneric",
          [t.name],
          t.start,
          t.end,
        );
      return "null";
    }
    if (t.name === "Ptr" || t.name === "MutPtr") {
      if (t.args.length !== 1)
        throw catalogued(
          "E0116",
          "resolve.pointerArgs",
          [t.name],
          t.start,
          t.end,
        );
      const to = this.resolveType(t.args[0]!);
      return this.host.tables.typing.pointerType(to, t.name === "MutPtr");
    }
    if (INTERIORS.has(t.name)) {
      if (t.args.length !== 1)
        throw catalogued(
          "E0116",
          "resolve.holdsArgs",
          [t.name],
          t.start,
          t.end,
        );
      const held = this.resolveType(t.args[0]!);
      return interior(
        this.host.tables.typing,
        interiorNamed(t.name),
        held,
        spanOf(t),
      );
    }
    if (t.name === "Dyn") {
      const of = t.args.length === 1 ? this.resolveType(t.args[0]!) : undefined;
      const o = this.recOf(of);
      if (
        o?.kind !== "interface" ||
        this.host.tables.typing.promiseElement(of!) !== undefined ||
        this.host.tables.typing.generatorElement(of!) !== undefined
      ) {
        throw catalogued("E0116", "resolve.dynArgs", [], t.start, t.end);
      }
      return this.host.tables.typing.dynType(of as InterfaceType);
    }
    if (t.name === "RegExp") {
      if (t.args.length !== 0)
        throw catalogued("E0106", "expr.noTypeArgs", [], t.start, t.end);
      return ANY_REGEX;
    }
    const block = blockNamed(t.name);
    if (block !== undefined) {
      if (t.args.length !== 0)
        throw catalogued("E0106", "expr.noTypeArgs", [t.name], t.start, t.end);
      return this.host.tables.typing.blockType(block);
    }
    // std's FileHandle's counted descriptor, which closes its file when the last count goes.
    if (t.name === "__FileDescriptor" && t.args.length === 0)
      return this.host.tables.typing.blockType("FileDescriptor");
    if (t.name === "Channel") {
      if (t.args.length !== 1)
        throw catalogued("E0116", "resolve.channelArgs", [], t.start, t.end);
      const held = this.resolveType(t.args[0]!);
      return channel(this.host.tables.typing, held, t);
    }
    // `ReadonlyMap` and `ReadonlySet` are shared borrows of a Map and a Set.
    if (
      t.name === "Map" ||
      t.name === "Set" ||
      t.name === "ReadonlyMap" ||
      t.name === "ReadonlySet"
    ) {
      const set = t.name.endsWith("Set");
      if (t.args.length !== (set ? 1 : 2))
        throw catalogued(
          "E0116",
          set ? "resolve.setArgs" : "resolve.mapArgs",
          [t.name],
          t.start,
          t.end,
        );
      const key = this.resolveType(t.args[0]!);
      const value = set ? "void" : this.resolveType(t.args[1]!);
      const made = collection(this.host.tables.typing, key, value, set, t);
      return t.name.startsWith("Readonly")
        ? this.host.tables.typing.refType(made, false)
        : made;
    }
    if (t.name === "shared") {
      if (t.args.length !== 1)
        throw catalogued("E0116", "resolve.sharedArgs", [], t.start, t.end);
      const held = this.resolveType(t.args[0]!);
      return shareable(this.host.tables.typing, held, t);
    }
    if (t.name === "Rc" || t.name === "Weak") {
      if (t.args.length !== 1)
        throw catalogued(
          "E0116",
          "resolve.holdsNodeArgs",
          [t.name],
          t.start,
          t.end,
        );
      const held = this.resolveType(t.args[0]!);
      return counted(
        this.host.tables.typing,
        held,
        t.name === "Rc" ? "Rc" : "Weak",
        spanOf(t),
      );
    }
    // A `JoinHandle<T>` written out is one whose task can't throw.
    if (t.name === "JoinHandle") {
      if (t.args.length !== 1)
        throw catalogued("E0116", "resolve.joinHandleArgs", [], t.start, t.end);
      const of = this.resolveType(t.args[0]!);
      const held = this.host.tables.typing.heldArgument(of);
      return this.host.tables.typing.handleType(held, undefined);
    }
    if (t.name === "Promise") {
      if (t.args.length !== 1)
        throw catalogued("E0116", "resolve.promiseArgs", [], t.start, t.end);
      const of = this.resolveType(t.args[0]!);
      const gives = this.host.tables.typing.heldArgument(of);
      return this.host.tables.typing.promiseInterface(gives);
    }
    // `Generator<T, R, N>`: what it yields, what its last `next()` gives, and what `next(x)`
    // sends it.
    if (t.name === "Generator" || t.name === "AsyncGenerator") {
      if (t.args.length < 1 || t.args.length > 3)
        throw catalogued(
          "E0116",
          "resolve.generatorArgs",
          [t.name],
          t.start,
          t.end,
        );
      let returned: Type | undefined = undefined;
      if (t.args.length > 1) {
        const written: Ref<TypeNode> = t.args[1]!;
        const r = this.resolveType(written);
        if (
          r !== "void" &&
          !(written.kind === "ref" && written.name === "undefined")
        ) {
          if (t.name === "AsyncGenerator")
            throw unsupported(
              "unsupported.asyncGeneratorReturnValues",
              written,
            );
          if (this.host.tables.typing.holdsRef(r))
            throw unsupported(
              "unsupported.generatorsReturningReferences",
              written,
            );
          returned = this.host.tables.typing.stored(r);
        }
      }
      const sends =
        t.args.length > 2 ? this.resolveType(t.args[2]!) : undefined;
      if (sends !== undefined && this.host.tables.typing.holdsRef(sends))
        throw unsupported(
          "unsupported.referencesSentIntoGenerators",
          t.args[2]!,
        );
      // What a generator yields, returns or is sent is a value it holds, so a function type there
      // is a stored callable.
      const of = this.resolveType(t.args[0]!);
      const yields = this.host.tables.typing.stored(of);
      const sent =
        sends === undefined ? undefined : this.host.tables.typing.stored(sends);
      const described = this.recOf(sent);
      if (described?.kind === "interface")
        throw catalogued(
          "E0115",
          this.host.tables.typing.generated(sent!)
            ? "resolve.generatorSendsGenerator"
            : "resolve.generatorSendsInterface",
          [described.name],
          t.args[2]!.start,
          t.args[2]!.end,
        );
      return t.name === "Generator"
        ? this.host.tables.typing.generatorInterface(yields, sent, returned)
        : this.host.tables.typing.asyncGeneratorInterface(yields, sent);
    }
    if (t.name === "Option") {
      if (t.args.length !== 1)
        throw catalogued("E0116", "resolve.optionArgs", [], t.start, t.end);
      const member = this.unionMember(t.args[0]!, true);
      return this.host.tables.typing.unionType([member, "null"]);
    }
    // `typeof C` names a class, which isn't a value, so it is read before the argument resolves.
    if (
      t.name === "ConstructorParameters" &&
      t.args.length === 1 &&
      !this.host.decls.aliases.has(t.name)
    ) {
      const of: Ref<TypeNode> = t.args[0]!;
      if (
        of.kind === "query" &&
        of.target.kind === "ref" &&
        of.target.args.length === 0 &&
        !of.target.name.includes(".") &&
        !this.inSight(of.target.name, of)
      ) {
        const params = this.host.constructorParams(of.target.name, spanOf(of));
        if (params !== undefined)
          return this.typeFns().parameterTuple(
            params,
            "ConstructorParameters",
            spanOf(t),
          );
      }
    }
    if (
      t.name === "InstanceType" &&
      t.args.length === 1 &&
      !this.host.decls.aliases.has(t.name)
    ) {
      const of: Ref<TypeNode> = t.args[0]!;
      if (
        of.kind === "query" &&
        of.target.kind === "ref" &&
        of.target.args.length === 0 &&
        !of.target.name.includes(".") &&
        !this.inSight(of.target.name, of)
      ) {
        const inst = this.host.classInstanceType(of.target.name, spanOf(of));
        if (inst !== undefined) return inst;
      }
    }
    // A class's lifetimes, written or left out, are no type arguments.
    const slots = this.host.decls.slots.get(t.name);
    const lifetime = slots === undefined ? undefined : [...slots];
    const skipping =
      lifetime !== undefined && t.args.length === lifetime.length;
    let args: Type[] = [];
    for (let i: usize = 0; i < t.args.length; i++)
      if (!skipping || !lifetime![i]!) args.push(this.resolveType(t.args[i]!));
    const written = this.host.decls.aliases.get(t.name);
    if (written !== undefined && written.js === undefined) {
      const made = this.madeAlias(t.name, args);
      if (made !== undefined) return made;
    }
    const alias = written === undefined ? undefined : cloneTypeAlias(written);
    // A package's object type is a JS handle of that shape; its other aliases are what they say.
    if (alias !== undefined && alias.js !== undefined) {
      const aliased = this.aliasType(alias, args, t);
      const r = this.recOf(aliased);
      if (r?.kind === "object" && r.tuple !== true)
        return this.host.tables.typing.blockType("JsValue", aliased);
      return aliased;
    }
    if (alias !== undefined) return this.aliasType(alias, args, t);
    const named = this.host.classNamed(t.name, copyTypes(args), spanOf(t));
    if (
      named !== undefined &&
      this.host.tables.typing.rec(named).abstract === true &&
      t.id !== this.host.resolverState.base
    )
      throw catalogued(
        "E0701",
        "resolve.abstractClassType",
        [t.name],
        t.start,
        t.end,
      );
    if (named !== undefined) return named;
    const parts = t.name.split(".");
    const owner = parts[0]!;
    const name = parts.length > 1 ? parts[1] : undefined;
    const isEnum = this.host.enums.has(owner);
    const data = isEnum && this.host.enums.get(owner)!.data !== undefined;
    if (data) {
      const instance = this.enumInstance(owner, args, t);
      if (name === undefined) return instance.type;
      const variant = instance.variants.get(name);
      if (variant !== undefined) return variant;
    }
    if (isEnum && name === undefined) return this.host.enumType(owner);
    const found = isEnum ? this.host.enumMember(owner, name!) : undefined;
    if (found !== undefined) return found;
    const plain =
      this.host.decls.interfaces.has(t.name) &&
      this.host.decls.interfaces.get(t.name)!.js === undefined;
    let held: Type[] = [];
    if (plain) {
      for (const a of args) held.push(this.host.tables.typing.heldArgument(a));
      const made = this.madeInterface(
        this.host.decls.interfaces.get(t.name)!,
        held,
      );
      if (made !== undefined) return made;
    }
    const declared = this.host.decls.interfaces.get(t.name);
    const trait = declared === undefined ? undefined : cloneInterface(declared);
    // A package's interface or class is a JS handle of its shape.
    if (trait !== undefined && trait.js !== undefined) {
      const viewed = this.interfaceOf(trait, args, t);
      return this.host.tables.typing.blockType("JsValue", viewed);
    }
    if (trait !== undefined) return this.interfaceOf(trait, held, t);
    // JavaScript's typed arrays, unless the program declares its own of the name.
    const typed = typedNamed(t.name);
    if (typed !== undefined) {
      if (t.args.length > 0)
        throw catalogued("E0106", "expr.noTypeArgs", [t.name], t.start, t.end);
      return this.host.tables.typing.typedArray(typed);
    }
    // Brands and units, unless the program declares its own of the name.
    if (t.name === "Unit") {
      let written: string | undefined = undefined;
      if (t.args.length > 1) {
        const text: Ref<TypeNode> = t.args[1]!;
        if (text.kind === "literal" && text.value.kind === "string")
          written = text.value.value;
      }
      const powers = written !== undefined ? unitPowers(written) : undefined;
      const base = t.args.length > 0 ? args[0] : undefined;
      if (
        t.args.length !== 2 ||
        base === undefined ||
        !isNumeric(base) ||
        powers === undefined
      )
        throw catalogued("E0116", "resolve.unitArgs", [], t.start, t.end);
      let cancels = true;
      for (const p of Object.values(powers)) if (p !== 0) cancels = false;
      if (cancels)
        throw catalogued(
          "E0116",
          "resolve.unitCancels",
          [written!, this.host.tables.typing.show(base)],
          t.start,
          t.end,
        );
      return this.host.tables.typing.unitType(base, powers);
    }
    if (t.name === "Brand") {
      if (t.args.length !== 2)
        throw catalogued("E0116", "resolve.brandArgs", [], t.start, t.end);
      return this.brand(
        args[0]!,
        args[1]!,
        spanOf(t.args[0]!),
        spanOf(t.args[1]!),
        {},
      );
    }
    if (REFINEMENTS.includes(t.name)) return this.refinement(t, args);
    // TypeScript's utility types, unless the program declares its own of the name.
    const utility = UTILITIES.get(t.name);
    if (utility !== undefined) {
      const count = utility[0];
      const example = utility[1];
      if (args.length !== count)
        throw catalogued(
          "E0106",
          count === 1 ? "resolve.utilityOneArg" : "resolve.utilityTwoArgs",
          [t.name, example],
          t.start,
          t.end,
        );
      let argAt: Span[] = [];
      for (const a of t.args) argAt.push(spanOf(a));
      // Over a JS handle, a utility type remakes its shape's fields, and gives a handle again.
      let shapes: (Type | undefined)[] = [];
      let handles = false;
      for (const a of args) {
        const shape = this.host.tables.typing.jsShape(a);
        if (shape !== undefined) handles = true;
        shapes.push(shape);
      }
      if (handles) {
        let given: Type[] = [];
        for (let k: usize = 0; k < args.length; k++) {
          const shape = shapes[k];
          if (shape === undefined) {
            given.push(args[k]!);
            continue;
          }
          let fields: Field[] = [];
          const record = this.host.tables.typing.rec(
            shape as Exclude<Type, string>,
          );
          for (const f of record.fields) fields.push(copyField(f));
          given.push(this.host.tables.typing.objectType(fields, true));
        }
        const made = this.typeFns().utility(t.name, given, spanOf(t), argAt);
        const r = this.recOf(made);
        if (r?.kind === "object" && r.tuple !== true)
          return this.host.tables.typing.blockType("JsValue", made);
        return made;
      }
      const waits = this.waitFor(t.name, args, spanOf(t));
      if (waits !== undefined) return waits;
      return this.typeFns().utility(t.name, args, spanOf(t), argAt);
    }
    // TypeScript's iterator types, unless the program declares its own of the name: an iterator is
    // what a generator is, an async one what an async generator is, and an iterable anything
    // `for...of` reads.
    if (ITERATORS.includes(t.name)) {
      if (args.length !== 1)
        throw catalogued(
          "E0116",
          "resolve.givesArgs",
          [t.name],
          t.start,
          t.end,
        );
      const gives = this.host.tables.typing.stored(args[0]!);
      if (t.name.startsWith("Async"))
        return this.host.tables.typing.asyncGeneratorInterface(gives);
      return t.name === "Iterable"
        ? this.host.tables.typing.iterableInterface(gives)
        : this.host.tables.typing.generatorInterface(gives);
    }
    if (t.name === "this")
      throw catalogued("E0105", "resolve.thisType", [], t.start, t.end);
    throw catalogued(
      "E0105",
      "resolve.cannotFindType",
      [
        t.name,
        didYouMean(t.name, [
          ...this.host.resolverState.scope.keys(),
          ...BUILT_IN_TYPES,
          "Array",
          "FixedArray",
          "Brand",
          "Unit",
          ...REFINEMENTS,
          "never",
          ...ITERATORS,
          ...UTILITIES.keys(),
          ...this.host.typeNames(t.start),
        ]),
      ],
      t.start,
      t.end,
    );
  }

  // TypeScript's brand idiom, `usize & { readonly __brand: "X" }`: a primitive and an object of
  // one property, whose type names the brand. An optional property makes a loose brand, which
  // the base fits too, as it does in TypeScript.
  /** @throws {CompileError} */
  private brandIdiom(
    this: Mut<this>,
    nodes: Ref<TypeNode[]>,
    sides: Ref<Type[]>,
  ): Type | undefined {
    if (sides.length !== 2) return undefined;
    const at: usize = typeof sides[0] === "string" ? 0 : 1;
    const base = sides[at]!;
    const other = sides[1 - at]!;
    const r = this.recOf(other);
    if (
      typeof base !== "string" ||
      r?.kind !== "object" ||
      r.tuple === true ||
      r.fields.length !== 1
    )
      return undefined;
    const field = copyField(r.fields[0]!);
    const tag =
      field.optional === "added"
        ? this.host.tables.typing.withoutNull(field.type)
        : field.type;
    // A property of a plain type, as in `i64 & { a: i64 }`, describes a value rather than naming one.
    if (typeof tag === "string") return undefined;
    let how: BrandHow = { field: field.name };
    if (field.optional !== undefined) how.loose = true;
    return this.brand(
      base,
      tag,
      spanOf(nodes[at]!),
      spanOf(nodes[1 - at]!),
      how,
    );
  }

  // `Range<min, max>`, `MinLength<n>` or `MaxLength<n>` on its own: a refinement waiting for the
  // base the intersection it is written in gives it.
  /** @throws {CompileError} */
  private refinement(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "ref" }>>,
    args: Ref<Type[]>,
  ): Type {
    const range = t.name === "Range";
    const example = range ? "i64 & Range<1, 100>" : `string & ${t.name}<64>`;
    if (this.host.resolverState.refinable !== t.start)
      throw catalogued(
        "E0116",
        "resolve.refinementIntersected",
        [t.name, example],
        t.start,
        t.end,
      );
    let bounds: bigint[] = [];
    for (const a of args) {
      const r = this.recOf(a);
      if (
        r?.kind === "literal" &&
        r.owner === undefined &&
        typeof r.value === "bigint"
      )
        bounds.push(r.value);
    }
    const wrong =
      bounds.length !== args.length ||
      args.length !== (range ? 2 : 1) ||
      (!range && bounds[0]! < 0n) ||
      (range && bounds[0]! > bounds[1]!);
    if (wrong)
      throw catalogued(
        "E0116",
        range ? "resolve.rangeArgs" : "resolve.lengthArgs",
        [t.name],
        t.start,
        t.end,
      );
    const refine: Refinement = range
      ? { range: { min: bounds[0]!, max: bounds[1]! } }
      : t.name === "MinLength"
        ? { minLength: bounds[0]! }
        : { maxLength: bounds[0]! };
    const tag = this.host.tables.typing.literalType(refinementText(refine));
    return this.host.tables.typing.brandType("never", tag, { refine });
  }

  // `B & Range<1, 100>` and the like: a brand of the primitive B whose values are checked against
  // every refinement written beside it. Undefined when no side is a refinement.
  /** @throws {CompileError} */
  private refined(
    this: Mut<this>,
    nodes: Ref<TypeNode[]>,
    sides: Ref<Type[]>,
  ): Type | undefined {
    let refine: Refinement = {};
    let base: [Type, Span] | undefined = undefined;
    let second: Span | undefined = undefined;
    let found = false;
    for (let i: usize = 0; i < sides.length; i++) {
      const r = this.recOf(sides[i]!);
      const at = spanOf(nodes[i]!);
      if (r?.kind !== "brand" || r.refine === undefined || r.base !== "never") {
        if (base === undefined) base = [sides[i]!, at];
        else if (second === undefined) second = at;
        continue;
      }
      found = true;
      const twice =
        (r.refine.range !== undefined && refine.range !== undefined) ||
        (r.refine.minLength !== undefined && refine.minLength !== undefined) ||
        (r.refine.maxLength !== undefined && refine.maxLength !== undefined);
      if (twice)
        throw catalogued(
          "E0116",
          "resolve.refinementTwice",
          [],
          at.start,
          at.end,
        );
      if (r.refine.range !== undefined)
        refine.range = { min: r.refine.range.min, max: r.refine.range.max };
      if (r.refine.minLength !== undefined)
        refine.minLength = r.refine.minLength;
      if (r.refine.maxLength !== undefined)
        refine.maxLength = r.refine.maxLength;
    }
    if (!found) return undefined;
    if (second !== undefined)
      throw catalogued(
        "E0116",
        "resolve.refinementOneType",
        [],
        second.start,
        second.end,
      );
    const whole = spanOf(nodes[0]!);
    if (base === undefined)
      throw catalogued(
        "E0116",
        "resolve.refinementNeedsType",
        [],
        whole.start,
        whole.end,
      );
    const [of, at] = base;
    const lengths =
      refine.minLength !== undefined || refine.maxLength !== undefined;
    if (refine.range !== undefined && lengths)
      throw catalogued(
        "E0116",
        "resolve.refinementRangeAndLengths",
        [],
        whole.start,
        whole.end,
      );
    if (refine.range !== undefined && !isNumeric(of))
      throw catalogued(
        "E0116",
        "resolve.rangeRefinesNumber",
        [this.host.tables.typing.show(of)],
        at.start,
        at.end,
      );
    if (refine.range !== undefined && isInteger(of)) {
      const { bits, signed } = integerInfo(of);
      const least = signed ? -(1n << BigInt(bits - 1)) : 0n;
      const most = (signed ? 1n << BigInt(bits - 1) : 1n << BigInt(bits)) - 1n;
      if (refine.range.min < least || refine.range.max > most)
        throw catalogued(
          "E0116",
          "expr.literalRange",
          [refinementText(refine), of, `${least}`, `${most}`],
          whole.start,
          whole.end,
        );
    }
    if (lengths && of !== "string")
      throw catalogued(
        "E0116",
        "resolve.lengthRefinesString",
        [this.host.tables.typing.show(of)],
        at.start,
        at.end,
      );
    if (
      refine.minLength !== undefined &&
      refine.maxLength !== undefined &&
      refine.minLength > refine.maxLength
    )
      throw catalogued(
        "E0116",
        "resolve.minLengthOverMax",
        [],
        whole.start,
        whole.end,
      );
    const tag = this.host.tables.typing.literalType(refinementText(refine));
    return this.host.tables.typing.brandType(of, tag, { refine });
  }

  // A brand's base is a primitive, and its tag is known where it is written, since nothing infers
  // a tag from a value.
  /** @throws {CompileError} */
  private brand(
    this: Mut<this>,
    base: Type,
    tag: Type,
    baseNode: Ref<Span>,
    tagNode: Ref<Span>,
    how: BrandHow,
  ): Type {
    if (
      typeof base !== "string" ||
      base === "void" ||
      base === "null" ||
      base === "never"
    ) {
      throw catalogued(
        "E0116",
        "resolve.brandBase",
        [this.host.tables.typing.show(base)],
        baseNode.start,
        baseNode.end,
      );
    }
    for (const u of this.host.tables.typing.partsOf(tag))
      if (this.kindOf(u) === "param")
        throw unsupported(
          "unsupported.brandTagsHoldingTypeParameters",
          tagNode,
        );
    return this.host.tables.typing.brandType(base, tag, how);
  }

  // `Ref<T>` borrows a T, and `Mut<T>` borrows it mutably.
  // `Ref<T, A>` also names the lifetime parameter it lives for, checked by the function.
  /** @throws {CompileError} */
  private reference(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "ref" }>>,
  ): Type {
    if (t.args.length !== 1 && t.args.length !== 2) {
      throw catalogued(
        "E0209",
        "resolve.referenceArgs",
        [t.name],
        t.start,
        t.end,
      );
    }
    const to = this.resolveType(t.args[0]!);
    const written: Ref<TypeNode> = t.args[0]!;
    if (to === "void" && written.kind === "ref" && written.name === "void")
      throw catalogued("E0118", "resolve.borrowVoid", [], t.start, t.end);
    if (this.kindOf(to) === "function")
      throw unsupported("unsupported.referencesToFunctions", t);
    // A type parameter standing for a reference makes one too.
    const lowered = this.host.tables.typing.lower(to);
    if (this.kindOf(lowered) === "ref")
      throw unsupported("unsupported.referencesToReferences", t);
    if (t.args.length < 2)
      return this.host.tables.typing.refType(to, t.name === "Mut", undefined);
    const life: Ref<TypeNode> = t.args[1]!;
    if (life.kind !== "ref" || life.args.length > 0)
      throw catalogued(
        "E0209",
        "resolve.lifetimeName",
        [],
        life.start,
        life.end,
      );
    return this.host.tables.typing.refType(to, t.name === "Mut", life.name);
  }

  // A union holds a bare reference only as a reference or nothing, `Ref<T> | null`, as Rust's
  // `Option<&T>` is; other references sit in object members a tag tells apart.
  /** @throws {CompileError} */
  private union(this: Mut<this>, nodes: Ref<TypeNode[]>): Type {
    let present: usize = 0;
    for (const n of nodes)
      if (!(
        n.kind === "ref" &&
        (n.name === "null" || n.name === "undefined") &&
        n.args.length === 0
      ))
        present++;
    const option = present === 1;
    let members: Type[] = [];
    for (const n of nodes) members.push(this.unionMember(n, option));
    return this.host.tables.typing.unionType(members);
  }

  // A union holds values, so an interface, which describes values without being one, can't be
  // a member, and neither can `void`.
  /** @throws {CompileError} */
  private unionMember(
    this: Mut<this>,
    node: Ref<TypeNode>,
    option = false,
  ): Type {
    const t = this.resolveType(node);
    // A type parameter standing for `void` is `undefined` here.
    if (t === "void" && node.kind === "ref" && node.name !== "void")
      return "null";
    if (t === "void")
      throw catalogued("E0118", "resolve.unionVoid", [], node.start, node.end);
    const r = this.recOf(t);
    // A `Promise<T>` member holds the future as a stored Promise, unpolled until awaited.
    if (
      r?.kind === "interface" &&
      this.host.tables.typing.promiseElement(t) !== undefined
    )
      return this.host.tables.typing.stored(t);
    if (r?.kind === "interface")
      throw catalogued(
        "E0115",
        "resolve.unionInterface",
        [r.name],
        node.start,
        node.end,
      );
    // A union holds a value, so a function type in one is a stored callable.
    if (r?.kind === "function" && r.generic !== undefined)
      throw catalogued(
        "E0115",
        "resolve.unionGenericFunction",
        [],
        node.start,
        node.end,
      );
    if (r?.kind === "function") return this.host.tables.typing.stored(t);
    if (r?.kind === "ref" && !option)
      throw catalogued(
        "E0801",
        "resolve.unionBareReferences",
        [],
        node.start,
        node.end,
      );
    return t;
  }

  /** @throws {CompileError} */
  private literal(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "string" || e.kind === "bool")
      return this.host.tables.typing.literalType(e.value);
    let value: bigint;
    if (e.kind === "unary" && e.op === "-" && e.operand.kind === "int")
      value = -e.operand.value;
    else if (e.kind === "int") value = e.value;
    else throw unsupported("unsupported.literalTypesThisKind", e);
    if (value > I64_MAX || value < -I64_MAX - 1n)
      throw catalogued("E0110", "expr.literalOverflowI64", [], e.start, e.end);
    return this.host.tables.typing.literalType(value);
  }

  // `A & B` of object types is one object type with the fields of both. With an interface it
  // is a combined bound: an interface with every side's fields and methods. A union of object
  // types as a side distributes, as in TypeScript: `A & (B | C)` is `(A & B) | (A & C)`.
  /** @throws {CompileError} */
  // A class intersected with interfaces or object types is the class: it gives its values'
  // layout, and each other side is checked against it here, once.
  /** @throws {CompileError} */
  private classSide(
    this: Mut<this>,
    nodes: Ref<TypeNode[]>,
    resolved: Ref<Type[]>,
  ): Type | undefined {
    let at: usize | undefined = undefined;
    for (let i: usize = 0; i < resolved.length; i++) {
      if (this.kindOf(resolved[i]!) !== "class") continue;
      if (at !== undefined)
        throw catalogued(
          "E0116",
          "resolve.intersectionClasses",
          [
            this.host.tables.typing.show(resolved[at]!),
            this.host.tables.typing.show(resolved[i]!),
          ],
          nodes[i]!.start,
          nodes[i]!.end,
        );
      at = i;
    }
    if (at === undefined) return undefined;
    const c = resolved[at]!;
    for (let i: usize = 0; i < resolved.length; i++) {
      if (i === at) continue;
      const side = resolved[i]!;
      const kind = this.kindOf(side);
      if (kind !== "interface" && kind !== "object")
        throw unsupported(
          "unsupported.intersectionsClassWithOtherThanInterfaces",
          nodes[i]!,
        );
      if (!this.host.conforms(c, side, spanOf(nodes[i]!)))
        throw catalogued(
          "E0107",
          "resolve.intersectionUnsatisfied",
          [this.host.tables.typing.show(c), this.host.tables.typing.show(side)],
          nodes[i]!.start,
          nodes[i]!.end,
        );
    }
    return c;
  }

  private unwrapParam(this: Ref<this>, t: Type): Type {
    let s = t;
    while (
      typeof s !== "string" &&
      this.host.tables.typing.kindOf(s) === "param"
    ) {
      const held = this.host.tables.typing.rec(s as ParamType).concrete;
      if (held === undefined) break;
      s = held;
    }
    return s;
  }

  private isEmptyObject(this: Ref<this>, t: Type): boolean {
    const r = this.recOf(t);
    return r?.kind === "object" && r.tuple !== true && r.fields.length === 0;
  }

  private isPrimAtom(this: Ref<this>, t: Type): boolean {
    const s = this.unwrapParam(t);
    if (typeof s === "string") return true;
    return this.host.tables.typing.kindOf(s) === "literal";
  }

  private isPrimOnly(this: Ref<this>, t: Type): boolean {
    const s = this.unwrapParam(t);
    if (this.isPrimAtom(s)) return true;
    const r = this.recOf(s);
    if (r?.kind === "brand" || r?.kind === "pattern") return true;
    if (r?.kind === "union")
      return r.members.every((m) => this.isPrimOnly(m));
    return false;
  }

  private hasPrimSide(this: Ref<this>, t: Type): boolean {
    const s = this.unwrapParam(t);
    if (this.isPrimAtom(s)) return true;
    const r = this.recOf(s);
    if (r?.kind === "union")
      return r.members.some((m) => this.hasPrimSide(m));
    return false;
  }

  private primSideOk(this: Ref<this>, t: Type): boolean {
    const s = this.unwrapParam(t);
    if (this.isPrimAtom(s)) return true;
    if (this.isEmptyObject(s) || this.host.tables.typing.isUnknown(s))
      return true;
    const r = this.recOf(s);
    return r?.kind === "brand" || r?.kind === "pattern" || r?.kind === "union";
  }

  private intersectPrimAtom(this: Mut<this>, a: Type, b: Type): Type {
    if (a === "never" || b === "never") return "never";
    if (this.host.tables.typing.isUnknown(a)) return b;
    if (this.host.tables.typing.isUnknown(b)) return a;
    if (a === b) return a;
    if (this.isEmptyObject(a)) {
      if (this.isEmptyObject(b)) return a;
      return b === "null" || b === "void" ? "never" : b;
    }
    if (this.isEmptyObject(b))
      return a === "null" || a === "void" ? "never" : a;
    if (typeof a === "string" && typeof b === "string") return "never";
    const ra = this.recOf(a);
    const rb = this.recOf(b);
    if (ra?.kind === "literal" && typeof b === "string")
      return this.host.tables.typing.baseOf(a as LiteralType) === b
        ? a
        : "never";
    if (rb?.kind === "literal" && typeof a === "string")
      return this.host.tables.typing.baseOf(b as LiteralType) === a
        ? b
        : "never";
    if (ra?.kind === "literal" && rb?.kind === "literal") return "never";
    if (ra?.kind === "pattern") {
      if (b === "string") return a;
      if (rb?.kind === "literal")
        return this.host.tables.typing.fits(b, a) ? b : "never";
      return "never";
    }
    if (rb?.kind === "pattern") {
      if (a === "string") return b;
      if (ra?.kind === "literal")
        return this.host.tables.typing.fits(a, b) ? a : "never";
      return "never";
    }
    if (ra?.kind === "brand") {
      if (typeof b === "string") return ra.base === b ? a : "never";
      if (rb?.kind === "literal")
        return this.host.tables.typing.fits(b, a) ? b : "never";
      if (rb?.kind === "brand") {
        if (this.host.tables.typing.fits(a, b)) return a;
        if (this.host.tables.typing.fits(b, a)) return b;
      }
      return "never";
    }
    if (rb?.kind === "brand") {
      if (typeof a === "string") return rb.base === a ? b : "never";
      if (ra?.kind === "literal")
        return this.host.tables.typing.fits(a, b) ? a : "never";
      return "never";
    }
    return "never";
  }

  private intersectPrim(this: Mut<this>, a: Type, b: Type): Type {
    const left = this.unwrapParam(a);
    const right = this.unwrapParam(b);
    if (left === "never" || right === "never") return "never";
    const lr = this.recOf(left);
    if (lr?.kind === "union") {
      let members: Type[] = [];
      for (const m of lr.members) members.push(this.intersectPrim(m, right));
      return this.host.tables.typing.unionType(members);
    }
    const rr = this.recOf(right);
    if (rr?.kind === "union") {
      let members: Type[] = [];
      for (const m of rr.members) members.push(this.intersectPrim(left, m));
      return this.host.tables.typing.unionType(members);
    }
    return this.intersectPrimAtom(left, right);
  }

  // `string & K`, `string & {}`, and other intersections narrowing a primitive by another side.
  // Returns undefined when the intersection belongs to object/interface merging or a refusal.
  /** @throws {CompileError} */
  private primitiveIntersection(
    this: Mut<this>,
    nodes: Ref<TypeNode[]>,
    sides: Ref<Type[]>,
  ): Type | undefined {
    let hasPrim = false;
    let hasUnitOrUnknown = false;
    let brandOrPattern: usize = 0;
    let mixedCount: usize = 0;
    let hasPrimOnly = false;
    for (const s of sides) {
      if (!this.primSideOk(s)) return undefined;
      if (this.hasPrimSide(s)) hasPrim = true;
      const isUnit =
        this.isEmptyObject(s) || this.host.tables.typing.isUnknown(s);
      if (isUnit) hasUnitOrUnknown = true;
      const k = this.kindOf(s);
      if (k === "brand" || k === "pattern") brandOrPattern++;
      const primOnly = this.isPrimOnly(s);
      if (primOnly) hasPrimOnly = true;
      else if (!isUnit) mixedCount++;
    }
    if (!hasPrim && !(brandOrPattern === 1 && hasUnitOrUnknown))
      return undefined;
    if (mixedCount > 1 && !hasPrimOnly) return undefined;
    for (let i: usize = 0; i < sides.length; i++) {
      if (openParam(this.host.tables.typing, sides[i]!, true) !== undefined)
        standIn(
          this.host.tables.typing,
          [sides[i]!],
          "an intersection",
          spanOf(nodes[i]!),
          true,
          false,
        );
    }
    let ordered: Type[] = [];
    for (const s of sides) if (this.isPrimOnly(s)) ordered.push(s);
    for (const s of sides) if (!this.isPrimOnly(s)) ordered.push(s);
    let acc = ordered[0]!;
    for (let i: usize = 1; i < ordered.length; i++)
      acc = this.intersectPrim(acc, ordered[i]!);
    return acc;
  }

  /** @throws {CompileError} */
  private intersection(this: Mut<this>, nodes: Ref<TypeNode[]>): Type {
    let resolved: Type[] = [];
    for (const node of nodes) {
      const refining = node.kind === "ref" && REFINEMENTS.includes(node.name);
      const was = this.host.resolverState.refinable;
      if (refining) this.host.resolverState.refinable = node.start;
      try {
        resolved.push(this.resolveType(node));
      } finally {
        this.host.resolverState.refinable = was;
      }
    }
    // A generic alias checked before any use, as `type Brand<K, T> = K & { __brand: T }`, is
    // known only per use.
    let open: ParamType | undefined = undefined;
    if (this.host.resolverState.deferring > 0) {
      for (const t of resolved) {
        const found = openParam(this.host.tables.typing, t, true);
        if (open === undefined) open = found;
      }
    }
    if (open !== undefined) return open;
    const refined = this.refined(nodes, resolved);
    if (refined !== undefined) return refined;
    const branded = this.brandIdiom(nodes, resolved);
    if (branded !== undefined) return branded;
    const owner = this.classSide(nodes, resolved);
    if (owner !== undefined) return owner;
    let unwrapped: Type[] = [];
    for (let i: usize = 0; i < nodes.length; i++) {
      // A type parameter holding the type it stands for is that type here.
      const s = this.unwrapParam(resolved[i]!);
      // One over a type parameter is computed for each instance, its type argument known.
      if (this.kindOf(s) === "param")
        standIn(
          this.host.tables.typing,
          [s],
          "an intersection",
          spanOf(nodes[i]!),
          false,
          false,
        );
      unwrapped.push(s);
    }
    const narrowed = this.primitiveIntersection(nodes, unwrapped);
    if (narrowed !== undefined) return narrowed;
    let sides: Type[] = [];
    for (let i: usize = 0; i < nodes.length; i++) {
      const s = unwrapped[i]!;
      const kind = this.kindOf(s);
      if (kind === "object" || kind === "interface") {
        sides.push(s);
        continue;
      }
      if (kind === "union" && this.objectMembers(s)) {
        sides.push(s);
        continue;
      }
      throw unsupported(
        kind === undefined || kind === "literal"
          ? "unsupported.intersectionsWithPrimitives"
          : kind === "union"
            ? "unsupported.intersectionsWithOtherUnions"
            : SIDE_FORMS.get(kind)!,
        nodes[i]!,
      );
    }
    const from = spanOf(nodes[0]!);
    const to = spanOf(nodes[nodes.length - 1]!);
    let distributes = false;
    for (const s of sides)
      if (
        this.host.tables.typing.kindOf(s as Exclude<Type, string>) === "union"
      )
        distributes = true;
    if (distributes) {
      for (let i: usize = 0; i < sides.length; i++) {
        if (
          this.host.tables.typing.kindOf(sides[i]! as Exclude<Type, string>) ===
          "interface"
        )
          throw unsupported(
            "unsupported.intersectionsInterfacesWithUnions",
            nodes[i]!,
          );
      }
      let combos: ObjectType[][] = [[]];
      for (const s of sides) {
        let choices: Type[] = [];
        const r = this.host.tables.typing.rec(s as Exclude<Type, string>);
        if (r.kind === "union") for (const m of r.members) choices.push(m);
        else choices.push(s);
        let unfolded: ObjectType[] = [];
        for (const m of choices)
          unfolded.push(
            (r.kind === "union"
              ? this.host.tables.typing.unfold(m)
              : m) as ObjectType,
          );
        let next: ObjectType[][] = [];
        for (const c of combos) {
          for (const m of unfolded) {
            let combo: ObjectType[] = [];
            for (const x of c) combo.push(x);
            combo.push(m);
            next.push(combo);
          }
        }
        combos = next;
      }
      let members: Type[] = [];
      let skipped: usize | undefined = undefined;
      for (let ci: usize = 0; ci < combos.length; ci++) {
        if (comboDisjoint(this.host.tables.typing, combos[ci]!)) {
          if (skipped === undefined) skipped = ci;
          continue;
        }
        let acc = combos[ci]![0]!;
        for (let k: usize = 1; k < combos[ci]!.length; k++)
          acc = merged(this.host.tables.typing, acc, combos[ci]![k]!, from, to);
        members.push(acc);
      }
      if (members.length === 0 && skipped !== undefined) {
        let acc = combos[skipped]![0]!;
        for (let k: usize = 1; k < combos[skipped]!.length; k++)
          acc = merged(
            this.host.tables.typing,
            acc,
            combos[skipped]![k]!,
            from,
            to,
          );
      }
      return this.host.tables.typing.unionType(members);
    }
    let objects: ObjectType[] = [];
    for (const s of sides) {
      let copied: Field[] = [];
      const record1 = this.host.tables.typing.rec(s as Exclude<Type, string>);
      for (const f of record1.fields) copied.push(copyField(f));
      const ordered = this.host.tables.typing.inDeclaredOrder(s, copied);
      objects.push(this.host.tables.typing.objectType(ordered, true));
    }
    let fields = objects[0]!;
    for (let k: usize = 1; k < objects.length; k++)
      fields = merged(this.host.tables.typing, fields, objects[k]!, from, to);
    let allObjects = true;
    for (const s of sides)
      if (
        this.host.tables.typing.kindOf(s as Exclude<Type, string>) !== "object"
      )
        allObjects = false;
    if (allObjects) return fields;
    let keys: string[] = [];
    for (const s of sides) keys.push(this.host.tables.typing.keyId(s));
    const key = keys.join(" & ");
    const known = this.host.resolverState.combined.get(key);
    if (known !== undefined) return known;
    let shown: string[] = [];
    for (const s of sides) shown.push(this.host.tables.typing.show(s));
    const found = this.host.tables.typing.interfaceType(shown.join(" & "));
    let r = this.host.tables.typing.rec(found);
    const record2 = this.host.tables.typing.rec(fields);
    for (const f of record2.fields) r.fields.push(copyField(f));
    this.host.tables.typing.setRec(found, r);
    let methods: Method[] = [];
    for (const s of sides) {
      const side = this.host.tables.typing.rec(s as Exclude<Type, string>);
      if (side.kind === "interface")
        for (const m of side.methods) methods.push(copyMethod(m));
    }
    for (const m of methods) {
      let at: usize | undefined = undefined;
      const have = this.host.tables.typing.rec(found).methods;
      for (let k: usize = 0; k < have.length; k++)
        if (at === undefined && have[k]!.name === m.name) at = k;
      if (at === undefined) {
        let added = this.host.tables.typing.rec(found);
        added.methods.push(copyMethod(m));
        this.host.tables.typing.setRec(found, added);
        continue;
      }
      const same = copyMethod(this.host.tables.typing.rec(found).methods[at]!);
      if (this.differ(same, m))
        throw catalogued(
          "E0114",
          "resolve.intersectionMethodTypes",
          [m.name],
          from.start,
          to.end,
        );
      if (same.omittable === true && m.omittable !== true) {
        // A side requiring the method makes the whole require it.
        let replaced = this.host.tables.typing.rec(found);
        replaced.methods[at] = copyMethod(m);
        this.host.tables.typing.setRec(found, replaced);
      }
    }
    // Kept only once both sides agree, so resolving it again still finds a conflict.
    this.host.resolverState.combined.set(key, found);
    return found;
  }

  // Whether two methods of one name have different types.
  private differ(this: Mut<this>, a: Ref<Method>, b: Ref<Method>): boolean {
    if (
      this.host.tables.typing.shapeKey(a.returns) !==
      this.host.tables.typing.shapeKey(b.returns)
    )
      return true;
    const thrownA =
      a.throws !== undefined
        ? this.host.tables.typing.shapeKey(a.throws)
        : undefined;
    const thrownB =
      b.throws !== undefined
        ? this.host.tables.typing.shapeKey(b.throws)
        : undefined;
    if (thrownA !== thrownB) return true;
    if (a.params.length !== b.params.length) return true;
    for (let i: usize = 0; i < a.params.length; i++)
      if (
        this.host.tables.typing.shapeKey(a.params[i]!) !==
        this.host.tables.typing.shapeKey(b.params[i]!)
      )
        return true;
    return false;
  }

  // Whether every member of a union, unfolded, is an object type.
  private objectMembers(this: Mut<this>, u: Type): boolean {
    if (typeof u === "string") return false;
    const count =
      this.host.tables.typing.kindOf(u) === "union"
        ? this.host.tables.typing.rec(u as UnionType).members.length
        : 0;
    for (let k: usize = 0; k < count; k++) {
      const m = this.host.tables.typing.rec(u as UnionType).members[k]!;
      if (this.kindOf(this.host.tables.typing.unfold(m)) !== "object")
        return false;
    }
    return true;
  }

  // An object type with a method, written in place, is an interface of its own, generic over the
  // type parameters around it, since its members may name them.
  /** @throws {CompileError} */
  private inlineTrait(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "object" }>>,
  ): InterfaceType {
    const scope = this.scopeCopy();
    let names: string[] = [];
    let args: Type[] = [];
    for (const [k, v] of scope) {
      names.push(k);
      args.push(v);
    }
    const name = `{} ${t.id} ${names.join(",")}`;
    refuseStatics(t.members);
    let seen: string[] = [];
    for (const m of t.members) {
      const name = memberName(m);
      if (name === undefined) continue;
      if (seen.includes(name))
        throw catalogued(
          "E0402",
          "resolve.duplicateMember",
          [name],
          m.start,
          m.end,
        );
      seen.push(name);
    }
    if (!this.host.resolverState.inline.has(name)) {
      let typeParams: TypeParam[] = [];
      for (const k of names)
        typeParams.push({
          id: nextId(this.host.tables.ids),
          name: k,
          constraint: undefined,
          default: undefined,
          modifiers: [],
          start: t.start,
          end: t.end,
        });
      let members: TypeMember[] = [];
      for (const m of t.members) members.push(cloneTypeMember(m));
      this.host.resolverState.inline.set(name, {
        id: nextId(this.host.tables.ids),
        kind: "interface",
        name,
        typeParams,
        extends: [],
        members,
        start: t.start,
        end: t.end,
      });
    }
    // An inline interface is made while resolving, so it is read from a copy.
    const known = this.madeInterface(
      this.host.resolverState.inline.get(name)!,
      args,
    );
    if (known !== undefined) return this.sameShape(known);
    const i = cloneInterface(this.host.resolverState.inline.get(name)!);
    const made = this.interfaceOf(i, args, t);
    return this.sameShape(made);
  }

  // Inline object types with the same members are one type wherever they are written, as in
  // TypeScript, so the first interface made with a shape stands for every other.
  private sameShape(this: Mut<this>, made: InterfaceType): InterfaceType {
    const shape = this.shapeOf(made, false);
    const found = this.host.resolverState.shapes.get(shape);
    if (found !== undefined) return found;
    this.host.resolverState.shapes.set(shape, made);
    const shown = this.shapeOf(made, true);
    let r = this.host.tables.typing.rec(made);
    r.name = `{ ${shown} }`;
    this.host.tables.typing.setRec(made, r);
    return made;
  }

  // An interface's members as one string: keyed by each type's shape, or shown as written.
  private shapeOf(
    this: Mut<this>,
    made: InterfaceType,
    shown: boolean,
  ): string {
    let parts: string[] = [];
    const fieldCount = this.host.tables.typing.rec(made).fields.length;
    for (let k: usize = 0; k < fieldCount; k++) {
      const f = copyField(this.host.tables.typing.rec(made).fields[k]!);
      const optional = f.optional !== undefined ? "?" : "";
      if (shown)
        parts.push(
          `${f.name}${optional}: ${this.host.tables.typing.show(f.type)}`,
        );
      else
        parts.push(
          `${f.name}${optional}:${this.host.tables.typing.shapeKey(f.type)}${f.readonly === true ? " readonly" : ""}`,
        );
    }
    const methodCount = this.host.tables.typing.rec(made).methods.length;
    for (let k: usize = 0; k < methodCount; k++) {
      const record = this.host.tables.typing.rec(made);
      const m: Ref<Method> = record.methods[k]!;
      const name = m.name;
      const omittable = m.omittable === true ? "?" : "";
      let params: Type[] = [];
      for (const p of m.params) params.push(p);
      const returns = m.returns;
      const throws = m.throws;
      const flags = `${m.mutable === true ? " mut" : ""}${m.owned === true ? " owned" : ""}`;
      let each: string[] = [];
      for (const p of params)
        each.push(
          shown
            ? this.host.tables.typing.show(p)
            : this.host.tables.typing.shapeKey(p),
        );
      if (shown) {
        const thrown =
          throws !== undefined
            ? ` throws ${this.host.tables.typing.show(throws)}`
            : "";
        parts.push(
          `${name}${omittable}(${each.join(", ")}): ${this.host.tables.typing.show(returns)}${thrown}`,
        );
      } else {
        const thrown =
          throws !== undefined
            ? ` throws ${this.host.tables.typing.shapeKey(throws)}`
            : "";
        parts.push(
          `${name}${omittable}(${each.join(",")}):${this.host.tables.typing.shapeKey(returns)}${thrown}${flags}`,
        );
      }
    }
    return parts.join(shown ? "; " : ";");
  }

  // The interface is registered before its members resolve, so a member may name it. A generic
  // interface is one interface per list of type arguments, its members seeing them.
  /** @throws {CompileError} */
  private interfaceOf(
    this: Mut<this>,
    i: Ref<Interface>,
    written: Type[],
    at: Ref<Span>,
  ): InterfaceType {
    const args = withDefaults(this.host, i.typeParams, written, undefined);
    if (args.length !== i.typeParams.length) {
      throw catalogued(
        "E0106",
        i.typeParams.length === 1
          ? "resolve.interfaceOneTypeArg"
          : "resolve.interfaceTypeArgs",
        [i.name, `${i.typeParams.length}`, `${args.length}`],
        at.start,
        at.end,
      );
    }
    // Every copy of a package's interface, one per import of it, is one type.
    const owner = i.jsSource !== undefined ? i.jsSource.id : i.id;
    if (!this.host.resolverState.traits.has(owner))
      this.host.resolverState.traits.set(
        owner,
        new Map<string, InterfaceType>(),
      );
    let keys: string[] = [];
    for (const a of args) keys.push(this.host.tables.typing.keyId(a));
    const key = keys.join(",");
    const found = this.host.resolverState.traits.get(owner)!.get(key);
    if (found !== undefined) return found;
    if (this.host.resolverState.traits.get(owner)!.size > 64)
      throw catalogued(
        "E0113",
        "resolve.interfaceNeverEnds",
        [i.name],
        at.start,
        at.end,
      );
    let shown: string[] = [];
    for (const a of args) shown.push(this.host.tables.typing.show(a));
    const t = this.host.tables.typing.interfaceType(
      args.length > 0 ? `${i.name}<${shown.join(", ")}>` : i.name,
    );
    if (args.length > 0) {
      let r = this.host.tables.typing.rec(t);
      let given: Type[] = [];
      for (const a of args) given.push(a);
      r.generic = { name: i.name, args: given };
      this.host.tables.typing.setRec(t, r);
    }
    let byArgs = this.host.resolverState.traits.get(owner)!;
    byArgs.set(key, t);
    this.host.resolverState.traits.set(owner, byArgs);
    const isInline = this.host.resolverState.inline.has(i.name);
    if (args.length > 0 && !isInline)
      this.host.tables.typing.noteInterfaceInstance(i.name, key, t);
    // Its members are written where it is declared, with its parameters standing for the arguments.
    const sight = this.enterSight(undefined);
    const scope = this.enterScope(paramBindings(i.typeParams, args));
    let res: InterfaceType;
    try {
      res = this.members(i, t);
    } finally {
      this.host.resolverState.scope = scope;
      this.host.resolverState.sight = sight;
    }
    if (args.length > 0) {
      const noted = isInline ? this.sameShape(res) : res;
      this.host.tables.typing.noteInterfaceInstance(i.name, key, noted);
      let lowered: Type[] = [];
      let changed = false;
      for (const a of args) {
        const l = this.host.tables.typing.lower(a);
        if (l !== a) changed = true;
        lowered.push(l);
      }
      if (changed) this.interfaceOf(i, lowered, at);
      let kept: Type[] = [];
      let keptChanged = false;
      for (const a of args) {
        const l = this.host.tables.typing.lowerKeepingBrands(a, true);
        if (l !== a) keptChanged = true;
        kept.push(l);
      }
      if (keptChanged) this.interfaceOf(i, kept, at);
    }
    return res;
  }

  /** @throws {CompileError} */
  private members(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
  ): InterfaceType {
    // A package's interface or class may declare again what it inherits, narrowing it, as
    // TypeScript lets a derived member replace its base's.
    let inherited = new Set<string>();
    const rawOrigins = this.host.decls.mergedInterfaces.get(i.name);
    let origins: Map<usize, usize> | undefined = undefined;
    if (rawOrigins !== undefined) {
      let copy = new Map<usize, usize>();
      for (const [id, idx] of rawOrigins) copy.set(id, idx);
      origins = copy;
    }
    let memberOrigin = new Map<string, Set<usize>>();
    let staticOrigin = new Map<string, Set<usize>>();
    for (const node of i.extends) {
      const declIdx = origins === undefined ? undefined : origins.get(node.id);
      // A package's interface or class extends another's shape, which a JS handle holds.
      const resolved = this.resolveType(node);
      const shape = this.host.tables.typing.jsShape(resolved);
      const base: Type = shape !== undefined ? shape : resolved;
      const b = this.recOf(base);
      if (
        b === undefined ||
        (b.kind !== "interface" && !(i.js !== undefined && b.kind === "object"))
      )
        throw catalogued(
          "E0702",
          "resolve.interfaceExtends",
          [],
          node.start,
          node.end,
        );
      let fields: Field[] = [];
      for (const f of b.fields) fields.push(copyField(f));
      let methods: Method[] = [];
      if (b.kind === "interface")
        for (const m of b.methods) methods.push(copyMethod(m));
      let statics: Method[] = [];
      let baseSelf: ParamType | undefined = undefined;
      if (b.kind === "interface" && b.statics !== undefined) {
        for (const m of b.statics) statics.push(copyMethod(m));
        baseSelf = b.self;
      }
      for (const f of fields) {
        if (fromOtherDecl(memberOrigin, f.name, declIdx)) {
          this.mergeExistingField(i, t, f.name, f, node);
          noteOrigin(memberOrigin, f.name, declIdx);
          continue;
        }
        this.noteMember(i, t, inherited, f.name, node, false, false);
        let r = this.host.tables.typing.rec(t);
        r.fields.push(copyField(f));
        this.host.tables.typing.setRec(t, r);
        inherited.add(f.name);
        noteOrigin(memberOrigin, f.name, declIdx);
      }
      for (const m of methods) {
        const name = m.name;
        if (fromOtherDecl(memberOrigin, name, declIdx)) {
          this.mergeExistingMethod(i, t, name, m, node);
          noteOrigin(memberOrigin, name, declIdx);
          continue;
        }
        this.noteMember(i, t, inherited, name, node, false, false);
        let r = this.host.tables.typing.rec(t);
        r.methods.push(copyMethod(m));
        this.host.tables.typing.setRec(t, r);
        inherited.add(name);
        noteOrigin(memberOrigin, name, declIdx);
      }
      if (baseSelf !== undefined)
        this.inheritStatics(
          i,
          t,
          statics,
          baseSelf,
          node,
          declIdx,
          staticOrigin,
        );
    }
    for (const m of i.members) {
      const declIdx = origins === undefined ? undefined : origins.get(m.id);
      // A package's member Fish can't type is refused only where a program uses it.
      if (i.js === undefined) {
        this.addMember(
          i,
          t,
          inherited,
          m,
          declIdx,
          memberOrigin,
          staticOrigin,
        );
        continue;
      }
      try {
        this.addMember(
          i,
          t,
          inherited,
          m,
          declIdx,
          memberOrigin,
          staticOrigin,
        );
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        // A member without a name, as an index or call signature, is never reached by one, but
        // still comes only with a value JS made.
        const key = memberName(m) ?? `[${m.kind}]`;
        if (!this.host.tables.typing.jsUntyped.has(t))
          this.host.tables.typing.jsUntyped.set(
            t,
            new Map<string, CompileError>(),
          );
        let untyped = this.host.tables.typing.jsUntyped.get(t)!;
        untyped.set(key, e);
        this.host.tables.typing.jsUntyped.set(t, untyped);
        if ("optional" in m && m.optional) {
          if (!this.host.tables.typing.jsOptional.has(t))
            this.host.tables.typing.jsOptional.set(t, new Set<string>());
          let optional = this.host.tables.typing.jsOptional.get(t)!;
          optional.add(key);
          this.host.tables.typing.jsOptional.set(t, optional);
        } else if (this.host.tables.typing.jsOptional.has(t)) {
          let optional = this.host.tables.typing.jsOptional.get(t)!;
          optional.delete(key);
          this.host.tables.typing.jsOptional.set(t, optional);
        }
      }
    }
    return t;
  }

  // Checks an incoming field from a merged interface declaration against an already-declared
  // member of the same name from an earlier declaration.
  /** @throws {CompileError} */
  private mergeExistingField<S extends Span>(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    name: string,
    incoming: Ref<Field>,
    at: Ref<S>,
  ): void {
    const r = this.host.tables.typing.rec(t);
    for (const prev of r.fields) {
      if (prev.name !== name) continue;
      if (sameField(this.host.tables.typing, prev, incoming)) return;
      throw catalogued(
        "E0402",
        "resolve.interfaceMergeMemberConflict",
        [
          name,
          i.name,
          showField(this.host.tables.typing, prev),
          showField(this.host.tables.typing, incoming),
        ],
        at.start,
        at.end,
      );
    }
    for (const prev of r.methods) {
      if (prev.name !== name) continue;
      throw catalogued(
        "E0402",
        "resolve.interfaceMergeMemberConflict",
        [
          name,
          i.name,
          showMethod(this.host.tables.typing, prev),
          showField(this.host.tables.typing, incoming),
        ],
        at.start,
        at.end,
      );
    }
  }

  // Checks an incoming method from a merged interface declaration against an already-declared
  // member of the same name from an earlier declaration.
  /** @throws {CompileError} */
  private mergeExistingMethod<S extends Span>(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    name: string,
    incoming: Ref<Method>,
    at: Ref<S>,
  ): void {
    const r = this.host.tables.typing.rec(t);
    for (const prev of r.methods) {
      if (prev.name !== name) continue;
      if (sameMethod(this.host.tables.typing, prev, incoming)) return;
      throw catalogued(
        "E0402",
        "resolve.interfaceMergeMemberConflict",
        [
          name,
          i.name,
          showMethod(this.host.tables.typing, prev),
          showMethod(this.host.tables.typing, incoming),
        ],
        at.start,
        at.end,
      );
    }
    for (const prev of r.fields) {
      if (prev.name !== name) continue;
      throw catalogued(
        "E0402",
        "resolve.interfaceMergeMemberConflict",
        [
          name,
          i.name,
          showField(this.host.tables.typing, prev),
          showMethod(this.host.tables.typing, incoming),
        ],
        at.start,
        at.end,
      );
    }
  }

  // Checks an incoming static method from a merged interface declaration against an
  // already-declared static of the same name from an earlier declaration.
  /** @throws {CompileError} */
  private mergeExistingStatic<S extends Span>(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    name: string,
    incoming: Ref<Method>,
    at: Ref<S>,
  ): void {
    const statics = this.host.tables.typing.rec(t).statics;
    if (statics === undefined) return;
    for (const prev of statics) {
      if (prev.name !== name) continue;
      if (sameMethod(this.host.tables.typing, prev, incoming)) return;
      throw catalogued(
        "E0402",
        "resolve.interfaceMergeStaticConflict",
        [
          name,
          i.name,
          showMethod(this.host.tables.typing, prev),
          showMethod(this.host.tables.typing, incoming),
        ],
        at.start,
        at.end,
      );
    }
  }

  // Records a member an interface declares or inherits, written at `at`: an interface may
  // require a method its base leaves optional, as TypeScript lets it, and a package's may
  // narrow what it inherits; otherwise each name is declared once.
  /** @throws {CompileError} */
  private noteMember<S extends Span>(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    inherited: Mut<Set<string>>,
    name: string,
    at: Ref<S>,
    method: boolean,
    optional: boolean,
  ): void {
    let omittable = false;
    const record3 = this.host.tables.typing.rec(t);
    for (const m of record3.methods)
      if (m.name === name && m.omittable === true) omittable = true;
    const requires = method && !optional && omittable;
    if ((i.js !== undefined || requires) && inherited.delete(name)) {
      let r = this.host.tables.typing.rec(t);
      let fields: Field[] = [];
      for (const f of r.fields) if (f.name !== name) fields.push(copyField(f));
      let methods: Method[] = [];
      for (const m of r.methods)
        if (m.name !== name) methods.push(copyMethod(m));
      r.fields = fields;
      r.methods = methods;
      this.host.tables.typing.setRec(t, r);
      return;
    }
    let field = false;
    const record4 = this.host.tables.typing.rec(t);
    for (const f of record4.fields) if (f.name === name) field = true;
    let declared = false;
    const record5 = this.host.tables.typing.rec(t);
    for (const m of record5.methods) if (m.name === name) declared = true;
    // A package's method declared with several signatures keeps each, as a call tries them.
    if (i.js !== undefined && method && declared && !field) return;
    if (field || declared) {
      if (method && declared)
        throw catalogued(
          "E0402",
          "resolve.interfaceOverloads",
          [name, i.name],
          at.start,
          at.end,
        );
      throw catalogued(
        "E0402",
        "resolve.interfaceDuplicateMember",
        [name, i.name],
        at.start,
        at.end,
      );
    }
  }

  // Adds a member an interface writes to its type.
  /** @throws {CompileError} */
  private addMember(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    inherited: Mut<Set<string>>,
    m: Ref<TypeMember>,
    declIdx: usize | undefined,
    memberOrigin: Mut<Map<string, Set<usize>>>,
    staticOrigin: Mut<Map<string, Set<usize>>>,
  ): void {
    if (m.kind === "method" && m.static === true) {
      this.addStatic(i, t, m, declIdx, staticOrigin);
      return;
    }
    if (m.kind === "method") {
      if (typeof m.name !== "string") throw symbolKey(m.name);
      if (m.optional && i.js !== undefined)
        throw unsupported("unsupported.optionalMethods", m);
      if (m.returns === undefined)
        throw catalogued(
          "E0104",
          "resolve.methodImplicitAny",
          [m.name],
          m.start,
          m.end,
        );
      const fromOther = fromOtherDecl(memberOrigin, m.name, declIdx);
      if (!fromOther)
        this.noteMember(i, t, inherited, m.name, m, true, m.optional);
      const self = m.params.length > 0 && isThisParam(m.params[0]!);
      const rest = restLast(m.params);
      if (rest && m.typeParams.length > 0)
        throw unsupported(
          "unsupported.restParametersInGenericInterfaceMethods",
          m.params[m.params.length - 1]!,
        );
      // A generic method's own type parameters stand for themselves in its signature.
      const around = this.scopeCopy();
      const own =
        m.typeParams.length > 0
          ? placeholders(
              this.host,
              m.typeParams,
              scopes(around, new Map<string, Type>()),
              undefined,
            )
          : new Map<string, Type>();
      const returns: Ref<TypeNode> = m.returns;
      let params: Type[] = [];
      let result: Type;
      let throws: Type | undefined = undefined;
      const outer = this.enterScope(scopes(around, own));
      try {
        for (let k: usize = self ? 1 : 0; k < m.params.length; k++)
          params.push(this.paramType(m.params[k]!));
        // What a JS method gives back is JS's own.
        result =
          i.js !== undefined
            ? this.resolveType(returns)
            : this.givenBack(returns);
        if (m.throws !== undefined) throws = this.resolveType(m.throws);
        if (throws !== undefined)
          throws = this.host.tables.typing.stored(throws);
        if (throws !== undefined && this.host.tables.typing.isNever(throws))
          throws = undefined;
      } finally {
        this.host.resolverState.scope = outer;
      }
      if (throws === "void")
        throw catalogued(
          "E0118",
          "check.throwsVoid",
          [],
          m.throws!.start,
          m.throws!.end,
        );
      if (throws !== undefined && this.host.tables.typing.holdsRef(throws))
        throw unsupported("unsupported.errorsHoldingReferences", m.throws!);
      if (
        throws !== undefined &&
        this.host.tables.typing.promiseElement(result) !== undefined
      )
        throw unsupported(
          "unsupported.interfaceMethodsGivingPromiseThrow",
          m.throws!,
        );
      let method: Method = {
        name: m.name,
        params,
        returns: result,
        mutable: self ? mutates(m.params[0]!) : false,
        owned: self ? owns(m.params[0]!) : false,
      };
      if (throws !== undefined) method.throws = throws;
      if (m.optional) method.omittable = true;
      if (rest) method.rest = true;
      const least = leastMethodArgs(m.params, self ? 1 : 0);
      if (least !== undefined) method.least = least;
      if (i.js !== undefined) {
        let optional: boolean[] = [];
        for (let k: usize = self ? 1 : 0; k < m.params.length; k++)
          optional.push(m.params[k]!.optional);
        method.optional = optional;
      }
      if (m.typeParams.length > 0) {
        let typeParams: TypeParam[] = [];
        for (const p of m.typeParams) typeParams.push(cloneTypeParam(p));
        let written: Param[] = [];
        for (let k: usize = self ? 1 : 0; k < m.params.length; k++)
          written.push(cloneParam(m.params[k]!));
        let node: FamilyNode = {
          typeParams,
          params: written,
          returns: cloneTypeNode(returns),
        };
        if (m.throws !== undefined) node.throws = cloneTypeNode(m.throws);
        let names: string[] = [];
        for (const p of m.typeParams) names.push(p.name);
        let placeholdersOwn: Type[] = [];
        for (const x of own.values()) placeholdersOwn.push(x);
        method.generic = { names, node, scope: around, own: placeholdersOwn };
      }
      if (fromOther) {
        this.mergeExistingMethod(i, t, m.name, method, m);
        noteOrigin(memberOrigin, m.name, declIdx);
        return;
      }
      let r = this.host.tables.typing.rec(t);
      r.methods.push(method);
      this.host.tables.typing.setRec(t, r);
      noteOrigin(memberOrigin, m.name, declIdx);
    } else {
      const f =
        m.kind === "get" || m.kind === "set"
          ? this.member(getterAsField(m))
          : this.member(m);
      const name = f.name;
      if (fromOtherDecl(memberOrigin, name, declIdx)) {
        this.mergeExistingField(i, t, name, f, m);
        noteOrigin(memberOrigin, name, declIdx);
        return;
      }
      this.noteMember(i, t, inherited, name, m, false, false);
      let r = this.host.tables.typing.rec(t);
      r.fields.push(f);
      this.host.tables.typing.setRec(t, r);
      noteOrigin(memberOrigin, name, declIdx);
    }
  }

  // The placeholder `this` stands for in an interface's static members: the type satisfying it.
  private selfOf(this: Mut<this>, t: InterfaceType): ParamType {
    const held = this.host.tables.typing.rec(t).self;
    if (held !== undefined) return held;
    const made = this.host.tables.typing.typeParameter("this", undefined);
    let r = this.host.tables.typing.rec(t);
    r.self = made;
    this.host.tables.typing.setRec(t, r);
    return made;
  }

  // A static method an interface declares, `static parse(s: string): this`, which a class
  // satisfies with a static method and a type parameter bounded by it calls as `T.parse(s)`.
  /** @throws {CompileError} */
  private addStatic(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    m: Ref<Extract<TypeMember, { kind: "method" }>>,
    declIdx: usize | undefined,
    staticOrigin: Mut<Map<string, Set<usize>>>,
  ): void {
    if (typeof m.name !== "string") throw symbolKey(m.name);
    const name = m.name;
    if (i.js !== undefined || this.host.resolverState.inline.has(i.name))
      throw catalogued(
        "E0702",
        "resolve.staticOutsideInterface",
        [],
        m.start,
        m.end,
      );
    if (m.optional)
      throw unsupported("unsupported.optionalStaticMembersInInterfaces", m);
    if (m.typeParams.length > 0)
      throw unsupported("unsupported.genericStaticMembersInInterfaces", m);
    if (m.returns === undefined)
      throw catalogued(
        "E0104",
        "resolve.staticImplicitAny",
        [name],
        m.start,
        m.end,
      );
    const fromOther = fromOtherDecl(staticOrigin, name, declIdx);
    const declared = this.host.tables.typing.rec(t).statics;
    if (
      !fromOther &&
      declared !== undefined &&
      declared.some((x) => x.name === name)
    )
      throw catalogued(
        "E0402",
        "resolve.interfaceDuplicateStatic",
        [name, i.name],
        m.start,
        m.end,
      );
    for (const p of m.params) {
      if (isThisParam(p))
        throw catalogued("E0706", "resolve.staticNoThis", [], p.start, p.end);
      if (p.rest)
        throw unsupported("unsupported.restParametersInInterfaceMethods", p);
    }
    const self = this.selfOf(t);
    let params: Type[] = [];
    let result: Type;
    let throws: Type | undefined = undefined;
    const around = this.scopeCopy();
    const outer = this.enterScope(
      scopes(around, new Map<string, Type>([["this", self]])),
    );
    try {
      for (const p of m.params) params.push(this.paramType(p));
      result = this.givenBack(m.returns!);
      if (m.throws !== undefined) throws = this.resolveType(m.throws!);
      if (throws !== undefined) throws = this.host.tables.typing.stored(throws);
      if (throws !== undefined && this.host.tables.typing.isNever(throws))
        throws = undefined;
    } finally {
      this.host.resolverState.scope = outer;
    }
    if (throws === "void")
      throw catalogued(
        "E0118",
        "check.throwsVoid",
        [],
        m.throws!.start,
        m.throws!.end,
      );
    if (throws !== undefined && this.host.tables.typing.holdsRef(throws))
      throw unsupported("unsupported.errorsHoldingReferences", m.throws!);
    let method: Method = { name, params, returns: result };
    if (throws !== undefined) method.throws = throws;
    const least = leastMethodArgs(m.params, 0);
    if (least !== undefined) method.least = least;
    if (fromOther) {
      this.mergeExistingStatic(i, t, name, method, m);
      noteOrigin(staticOrigin, name, declIdx);
      return;
    }
    let r = this.host.tables.typing.rec(t);
    let statics: Method[] =
      r.statics !== undefined ? r.statics.map((x) => copyMethod(x)) : [];
    statics.push(method);
    r.statics = statics;
    this.host.tables.typing.setRec(t, r);
    noteOrigin(staticOrigin, name, declIdx);
  }

  // The static members a base interface declares, `this` in them now standing for what satisfies
  // the interface extending it.
  /** @throws {CompileError} */
  private inheritStatics<S extends Span>(
    this: Mut<this>,
    i: Ref<Interface>,
    t: InterfaceType,
    from: Ref<Method[]>,
    base: ParamType,
    at: Ref<S>,
    declIdx: usize | undefined,
    staticOrigin: Mut<Map<string, Set<usize>>>,
  ): void {
    let swap = new TypeMap<Type, Type>();
    swap.set(base, this.selfOf(t));
    for (const m of from) {
      let method: Method = {
        name: m.name,
        params: m.params.map((p) => this.host.tables.typing.replaced(p, swap)),
        returns: this.host.tables.typing.replaced(m.returns, swap),
      };
      if (m.throws !== undefined) {
        const rep = this.host.tables.typing.replaced(m.throws, swap);
        if (!this.host.tables.typing.isNever(rep)) method.throws = rep;
      }
      if (m.least !== undefined) method.least = m.least;
      if (fromOtherDecl(staticOrigin, m.name, declIdx)) {
        this.mergeExistingStatic(i, t, m.name, method, at);
        noteOrigin(staticOrigin, m.name, declIdx);
        continue;
      }
      let r = this.host.tables.typing.rec(t);
      let statics: Method[] =
        r.statics !== undefined ? r.statics.map((x) => copyMethod(x)) : [];
      if (statics.some((x) => x.name === m.name))
        throw catalogued(
          "E0402",
          "resolve.interfaceDuplicateStatic",
          [m.name, i.name],
          at.start,
          at.end,
        );
      statics.push(method);
      r.statics = statics;
      this.host.tables.typing.setRec(t, r);
      noteOrigin(staticOrigin, m.name, declIdx);
    }
  }

  // An alias met again while its own type is made leads back to itself: that is where the
  // compiler puts a pointer, a recursive type standing for the alias's type.
  /** @throws {CompileError} */
  private aliasType(
    this: Mut<this>,
    a: Ref<TypeAlias>,
    written: Ref<Type[]>,
    at: Ref<Span>,
  ): Type {
    const args = withDefaults(this.host, a.typeParams, written, undefined);
    if (args.length !== a.typeParams.length) {
      throw catalogued(
        "E0106",
        a.typeParams.length === 1
          ? "resolve.aliasOneTypeArg"
          : "resolve.aliasTypeArgs",
        [a.name, `${a.typeParams.length}`, `${args.length}`],
        at.start,
        at.end,
      );
    }
    let keys: string[] = [];
    for (const x of args) keys.push(this.host.tables.typing.keyId(x));
    const key = `${a.name}<${keys.join(",")}>`;
    const done = this.resolvedAs(key);
    if (done !== undefined) return done;
    // A group of aliases naming one another is entered at its root, whichever member is read.
    if (!this.host.resolverState.resolving.has(key) && args.length === 0) {
      if (!this.host.resolverState.aliasRootsMade) {
        this.host.resolverState.aliasRoots = aliasRoots(
          this.host.decls.aliases,
          this.host.tables.files,
        );
        this.host.resolverState.aliasRootsMade = true;
        for (const rooted of this.host.resolverState.aliasRoots.values())
          this.host.resolverState.groupRoots.add(rooted);
      }
      const root = this.host.resolverState.aliasRoots.get(a.name);
      const rootKey = root !== undefined ? `${root}<>` : "";
      const rootWritten =
        root === undefined ? undefined : this.host.decls.aliases.get(root);
      if (
        rootWritten !== undefined &&
        rootWritten.typeParams.length === 0 &&
        !this.host.resolverState.resolving.has(rootKey) &&
        !this.host.resolverState.signing.has(rootKey) &&
        !this.host.resolverState.resolved.has(rootKey)
      ) {
        const rootAlias = cloneTypeAlias(rootWritten);
        this.aliasType(rootAlias, [], rootAlias);
        const nowDone = this.resolvedAs(key);
        if (nowDone !== undefined) return nowDone;
      }
    }
    // Inside a generic alias checked before any use, another alias given its placeholders is only
    // checked for its arguments: following it could recurse without end.
    let open: ParamType | undefined = undefined;
    if (
      this.host.resolverState.deferring > 0 &&
      this.host.resolverState.resolving.size > 0
    ) {
      for (const t of args) {
        const found = openParam(this.host.tables.typing, t, true);
        if (open === undefined) open = found;
      }
    }
    if (open !== undefined) return open;
    let laying = false;
    for (const layout of this.host.resolverState.layouts)
      if (layout.has(key)) laying = true;
    if (laying) {
      throw catalogued(
        "E0113",
        "resolve.aliasFieldsPending",
        [a.name],
        at.start,
        at.end,
      );
    }
    if (this.host.resolverState.resolving.has(key)) {
      const known = this.host.resolverState.recursives.get(key);
      if (known !== undefined) return known;
      // A std alias may be shown by another name than the one it is linked under.
      const name = a.shown ?? a.name;
      let shown: string[] = [];
      for (const x of args) shown.push(this.host.tables.typing.show(x));
      let given: Type[] = [];
      for (const x of args) given.push(x);
      const back = this.host.tables.typing.recursiveType(
        args.length > 0 ? `${name}<${shown.join(", ")}>` : name,
        given,
      );
      this.host.resolverState.recursives.set(key, back);
      this.host.resolverState.recursiveAliases.set(back, a.name);
      return back;
    }
    // A type that branches as it recurses grows exponentially, so the whole program's type
    // evaluation has a budget, as TypeScript caps instantiations.
    if (this.host.resolverState.resolving.size === 0)
      this.host.resolverState.computed = 0;
    if (++this.host.resolverState.computed > 20_000)
      throw catalogued(
        "E0113",
        "resolve.aliasTooMany",
        [a.name],
        at.start,
        at.end,
      );
    if (this.host.resolverState.resolving.size > 64)
      throw catalogued(
        "E0113",
        "resolve.aliasTooDeep",
        [a.name],
        at.start,
        at.end,
      );
    const signs =
      !this.host.resolverState.signing.has(key) && writesFunction(a.type);
    if (signs) this.host.resolverState.signing.add(key);
    else this.host.resolverState.resolving.add(key);
    let type: Type;
    try {
      // An alias's body sees the names where it is declared, not where it is used.
      const bindings = paramBindings(a.typeParams, args);
      type = this.resolveDeclared(bindings, a.type);
    } finally {
      if (signs) this.host.resolverState.signing.delete(key);
      else this.host.resolverState.resolving.delete(key);
    }
    const inner = signs ? this.resolvedAs(key) : undefined;
    if (inner !== undefined) return inner;
    const back = this.host.resolverState.recursives.get(key);
    // Only a structure can hold a type again: `type A = B | null` with `type B = A` would be a
    // name for nothing but itself.
    const r = this.recOf(type);
    if (
      back !== undefined &&
      (type === back || (r?.kind === "union" && r.members.includes(back)))
    ) {
      throw catalogued(
        "E0113",
        "resolve.aliasCircular",
        [a.name],
        a.start,
        a.end,
      );
    }
    if (back !== undefined) {
      this.host.tables.typing.standsFor(back, type);
      this.host.resolverState.recursiveAliases.set(back, a.name);
      this.host.tables.typing.noteRecursiveInstance(a.name, key, back);
      this.remakeLowered(back, args);
    }
    if (args.length === 0 && this.host.tables.versionSpecs.has(a.start)) {
      const vr = this.recOf(type);
      if (vr?.kind !== "object" || vr.tuple === true || vr.match === true)
        throw new CompileError(
          "E1104",
          `'@version' on '${a.name}' requires an object type, data-only interface, or '@derive(Json)' class`,
          a.start,
          a.end,
        );
      type = this.host.tables.typing.versionedObject(
        type as ObjectType,
        `${a.name}@${a.start}`,
      );
    }
    if (this.host.tables.strictJsonTypes.has(a.start)) {
      const sr = this.recOf(type);
      if (sr?.kind !== "object" || sr.tuple === true || sr.match === true)
        throw new CompileError(
          "E1104",
          `'@json.strict' on '${a.name}' requires an object type, data-only interface, or '@derive(Json)' class`,
          a.start,
          a.end,
        );
      type = this.host.tables.typing.strictObject(type as ObjectType);
    }
    this.host.resolverState.resolved.set(key, type);
    // One that leads back to itself has one type, which its own pointer stands for.
    let waits: RecursiveType[] = [];
    if (back === undefined && this.host.resolverState.resolving.size > 0)
      waits = this.host.tables.typing.unfinishedIn(type);
    if (waits.length > 0) this.host.resolverState.unfinished.set(key, waits);
    else this.host.resolverState.unfinished.delete(key);
    this.settleWaiting(key);
    if (
      args.length === 0 &&
      (this.host.resolverState.aliasRoots.has(a.name) ||
        this.host.resolverState.groupRoots.has(a.name))
    )
      this.host.resolverState.groupTypes.set(type, a.name);
    return type;
  }

  // A field written as an alias of the group of aliases being resolved, alone or beside `undefined`
  // or `null`: the pointer it is stored behind, a recursive type standing for the alias, and
  // whether it was written beside an empty member. An alias still being made is that already, and
  // one met here after it was made would otherwise sit in the field whole, as large as its largest
  // member, although its own fields lead back to the type holding this one. Arrays, tuples and a
  // union's own members are left as they are, and so is an alias that is no object or union of
  // objects.
  /** @throws {CompileError} */
  private boxedField(
    this: Mut<this>,
    written: Ref<TypeNode>,
  ): { type: Type; empty: boolean } | undefined {
    if (this.host.resolverState.resolving.size === 0) return undefined;
    let named: TypeNode | undefined = undefined;
    let empty = false;
    if (written.kind === "ref") named = cloneTypeNode(written);
    else if (written.kind === "union" && written.types.length === 2) {
      for (const u of written.types) {
        if (
          (u.kind === "ref" &&
            u.args.length === 0 &&
            (u.name === "undefined" || u.name === "null")) ||
          (u.kind === "literal" && u.value.kind === "null")
        )
          empty = true;
        else if (u.kind === "ref") named = cloneTypeNode(u);
      }
      if (!empty) return undefined;
    }
    if (named === undefined || named.kind !== "ref" || named.args.length !== 0)
      return undefined;
    const written1 = this.host.decls.aliases.get(named.name);
    if (written1 === undefined) return undefined;
    const root =
      this.host.resolverState.aliasRoots.get(named.name) ?? named.name;
    if (
      !this.host.resolverState.groupRoots.has(root) ||
      !this.host.resolverState.resolving.has(`${root}<>`)
    )
      return undefined;
    // The alias as any reference to it resolves, which also makes it when this is the first.
    const plain = this.resolveType(named);
    if (this.host.resolverState.groupTypes.get(plain) !== named.name)
      return undefined;
    // Only a group's nodes, an object or a union of objects. A union holding a primitive or
    // another alias's pointer is small as it stands, and `typeof` and a nested pattern read such
    // a field by the union it is written as.
    const shape = this.recOf(plain);
    const node =
      shape?.kind === "object"
        ? shape.tuple !== true
        : shape?.kind === "union" &&
          shape.members.every(
            (member) => this.host.tables.typing.kindOf(member) === "object",
          );
    if (!node) return undefined;
    const key = `${named.name}<>`;
    let back = this.host.resolverState.recursives.get(key);
    if (back === undefined) {
      const made = this.host.tables.typing.recursiveType(
        written1.shown ?? written1.name,
        [],
      );
      this.host.resolverState.recursives.set(key, made);
      this.host.tables.typing.standsFor(made, plain);
      this.host.resolverState.recursiveAliases.set(made, named.name);
      this.host.tables.typing.noteRecursiveInstance(named.name, key, made);
      back = made;
    }
    return { type: back!, empty };
  }

  // `{ [K in C as N]: X }`: a field for each key C names, its type X with K bound to the key. Over
  // `keyof T` it keeps T's optional and readonly fields unless a modifier says otherwise, and
  // `as` renames each key, or drops one renamed to `never`.
  /** @throws {CompileError} */
  private mapped(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "mapped" }>>,
  ): Type {
    const homomorphic =
      t.constraint.kind === "operator" && t.constraint.op === "keyof"
        ? this.resolveType(t.constraint.type)
        : undefined;
    const keys = this.resolveType(t.constraint);
    if (t.type === undefined)
      throw catalogued(
        "E0114",
        "resolve.mappedNeedsType",
        [t.name],
        t.start,
        t.end,
      );
    const held = standIn(
      this.host.tables.typing,
      homomorphic !== undefined ? [homomorphic, keys] : [keys],
      "a mapped type",
      spanOf(t.constraint),
      false,
      this.host.resolverState.deferring > 0,
    );
    if (held !== undefined) {
      let bound = this.scopeCopy();
      bound.set(t.name, held);
      if (t.as !== undefined) this.resolveIn(bound, t.as);
      this.resolveIn(bound, t.type);
      return held;
    }
    const source: Field[] =
      homomorphic !== undefined
        ? this.typeFns().fieldsOf(
            homomorphic,
            "a mapped type",
            spanOf(t.constraint),
          )
        : [];
    let fields: Field[] = [];
    const names: string[] =
      keys === "never"
        ? []
        : this.typeFns().keysOf(keys, "a mapped type", spanOf(t.constraint));
    for (const key of names) {
      let bound = this.scopeCopy();
      bound.set(t.name, this.host.tables.typing.literalType(key));
      const renamed =
        t.as !== undefined
          ? this.resolveIn(bound, t.as)
          : this.host.tables.typing.literalType(key);
      const asAt = t.as !== undefined ? spanOf(t.as) : spanOf(t);
      const names: string[] =
        renamed === "never"
          ? []
          : this.typeFns().keysOf(renamed, "a mapped type's 'as' clause", asAt);
      // A key the 'as' clause drops has no field, so its value type is never asked for.
      if (names.length === 0) continue;
      const resolved = this.resolveIn(bound, t.type);
      const value = storable(this.host.tables.typing, resolved, spanOf(t.type));
      let from: Field | undefined = undefined;
      for (const f of source)
        if (from === undefined && f.name === key) from = copyField(f);
      const readonly =
        t.readonly !== undefined
          ? t.readonly === "+"
          : from !== undefined && from.readonly === true;
      const optional = from !== undefined ? from.optional : undefined;
      for (const name of names) {
        for (const f of fields)
          if (f.name === name)
            throw catalogued(
              "E0114",
              "resolve.mappedRenamedTwice",
              [name],
              asAt.start,
              asAt.end,
            );
        let field: Field;
        if (t.optional === "+")
          field = this.host.tables.typing.optionalField(name, value);
        else if (t.optional === "-")
          field = {
            name,
            type:
              optional === "added"
                ? this.host.tables.typing.withoutNull(value)
                : value,
          };
        else if (optional === "added" || optional === "held")
          field = this.kept(name, value, optional);
        else field = { name, type: value };
        if (readonly) field.readonly = true;
        fields.push(field);
      }
    }
    return this.host.tables.typing.objectType(fields, true);
  }

  // A field a homomorphic mapped type keeps optional: its null is the one `?` added unless the
  // new type held one of its own as the old did.
  private kept(
    this: Mut<this>,
    name: string,
    value: Type,
    was: "added" | "held",
  ): Field {
    const r = this.recOf(value);
    const own =
      value === "null" || (r?.kind === "union" && r.members.includes("null"));
    const type = own
      ? value
      : this.host.tables.typing.unionType([value, "null"]);
    let field: Field = { name, type, optional: "added" };
    if (was === "held" && own) field.optional = "held";
    return field;
  }

  // `T extends U ? X : Y`: X when every value of T fits U. A check type that is a bare type
  // parameter distributes over the union it stands for, each member checked on its own, as in
  // TypeScript.
  /** @throws {CompileError} */
  private conditional(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "conditional" }>>,
  ): Type {
    const naked =
      t.check.kind === "ref" &&
      t.check.args.length === 0 &&
      this.host.resolverState.scope.has(t.check.name)
        ? t.check.name
        : undefined;
    let check = this.resolveType(t.check);
    const c = this.recOf(check);
    if (c?.kind === "param" && c.concrete !== undefined) check = c.concrete;
    const held = standIn(
      this.host.tables.typing,
      [check],
      "a conditional type",
      spanOf(t.check),
      true,
      this.host.resolverState.deferring > 0,
    );
    if (held !== undefined) return this.branches(t, held);
    try {
      if (naked !== undefined && check === "never") return "never";
      const r = this.recOf(check);
      if (naked !== undefined && r?.kind === "union") {
        let members: Type[] = [];
        for (const m of r.members) members.push(m);
        const outer = this.scopeCopy();
        let decided: Type[] = [];
        try {
          for (const m of members) {
            let bound = scopes(outer, new Map<string, Type>());
            bound.set(naked, m);
            this.host.resolverState.scope = bound;
            decided.push(this.decide(t, m));
          }
        } finally {
          this.host.resolverState.scope = outer;
        }
        return this.host.tables.typing.unionType(decided);
      }
      return this.decide(t, check);
    } catch (e) {
      if (e instanceof Open) return this.branches(t, e.param);
      throw e;
    }
  }

  // A conditional a generic alias's placeholder decides, while the alias is checked before any
  // use: both branches are still checked, each `infer` name standing for an unknown type, and the
  // placeholder stands in for the result.
  /** @throws {CompileError} */
  private branches(
    this: Mut<this>,
    t: Ref<Extract<TypeNode, { kind: "conditional" }>>,
    held: Type,
  ): Type {
    let names = new Map<string, Type>();
    for (const n of inferNames(t.extends))
      names.set(n, this.host.tables.typing.typeParameter(n, undefined));
    const bound = this.scopeAnd(names);
    this.resolveIn(bound, t.then);
    this.resolveType(t.else);
    return held;
  }

  // One check type's branch: the true one, with what each `infer` matched in scope, when the
  // check type fits the extends type.
  /** @throws {CompileError | Open} */
  private decide(this: Mut<this>, t: Ref<TypeNode>, check: Type): Type {
    if (t.kind !== "conditional") return check;
    const names = inferNames(t.extends);
    if (names.size === 0) {
      const extended = this.resolveType(t.extends);
      const against = this.comparable(extended, spanOf(t.extends));
      if (this.conforms(check, against, spanOf(t.extends)))
        return this.resolveType(t.then);
      return this.resolveType(t.else);
    }
    let found = new Map<string, Type>();
    if (!this.matches(t.extends, check, found)) return this.resolveType(t.else);
    for (const name of names) {
      if (!found.has(name))
        throw catalogued(
          "E0114",
          "resolve.inferMissingOptional",
          [name, this.host.tables.typing.show(check)],
          t.extends.start,
          t.extends.end,
        );
    }
    return this.resolveIn(this.scopeAnd(found), t.then);
  }

  // A type a conditional compares against, which can't hold a type parameter of generic code,
  // since fitting it would be decided once for every instance.
  /** @throws {CompileError | Open} */
  private comparable(this: Mut<this>, type: Type, at: Ref<Span>): Type {
    const open = openParam(this.host.tables.typing, type, true);
    if (open !== undefined && this.host.resolverState.deferring > 0)
      throw new Open(open);
    standIn(
      this.host.tables.typing,
      [type],
      "a conditional type",
      at,
      true,
      false,
    );
    return type;
  }

  // Whether `t` fits the pattern `p`, recording in `found` the type each `infer` in it stands
  // for; a name inferred twice stands for the union of both. The pattern's form is checked
  // before the type it is matched against, so a refused form is refused for every type.
  /** @throws {CompileError | Open} */
  private matches(
    this: Mut<this>,
    p: Ref<TypeNode>,
    t: Type,
    found: Mut<Map<string, Type>>,
  ): boolean {
    if (inferNames(p).size === 0) {
      const resolved = this.resolveType(p);
      const against = this.comparable(resolved, spanOf(p));
      return this.conforms(t, against, spanOf(p));
    }
    const kind = this.kindOf(t);
    if (kind === "param") {
      const concrete = this.host.tables.typing.rec(t as ParamType).concrete;
      if (concrete !== undefined) return this.matches(p, concrete, found);
    }
    if (p.kind === "infer") {
      if (p.constraint !== undefined) {
        const constraint = this.resolveType(p.constraint);
        const against = this.comparable(constraint, spanOf(p.constraint));
        if (!this.conforms(t, against, spanOf(p.constraint))) return false;
      }
      const prior = found.get(p.name);
      found.set(
        p.name,
        prior !== undefined ? this.host.tables.typing.unionType([prior, t]) : t,
      );
      return true;
    }
    if (p.kind === "array") {
      if (kind !== "array") return false;
      return this.matches(
        p.element,
        this.host.tables.typing.rec(t as ArrayType).element,
        found,
      );
    }
    if (p.kind === "ref" && p.name === "Array" && p.args.length === 1) {
      if (kind !== "array") return false;
      return this.matches(
        p.args[0]!,
        this.host.tables.typing.rec(t as ArrayType).element,
        found,
      );
    }
    if (p.kind === "ref" && p.name === "Promise" && p.args.length === 1) {
      const promised = this.host.tables.typing.promiseElement(t);
      const gives =
        promised !== undefined
          ? promised
          : kind === "future"
            ? this.host.tables.typing.rec(t as FutureType).gives
            : undefined;
      return gives !== undefined && this.matches(p.args[0]!, gives, found);
    }
    // `Option<infer U>` is `U | null`: the empty value matches with nothing for U, anything else is U.
    if (p.kind === "ref" && p.name === "Option" && p.args.length === 1) {
      if (t === "null") return this.matches(p.args[0]!, "never", found);
      const present = this.host.tables.typing.withoutNull(t);
      return this.matches(p.args[0]!, present, found);
    }
    if (
      p.kind === "ref" &&
      (p.name === "Ref" || p.name === "Mut") &&
      p.args.length === 1
    ) {
      if (kind !== "ref") return false;
      const mutable = this.host.tables.typing.rec(t as RefType).mutable;
      const to = this.host.tables.typing.rec(t as RefType).to;
      return (
        mutable === (p.name === "Mut") && this.matches(p.args[0]!, to, found)
      );
    }
    if (p.kind === "ref") {
      if (kind !== "class") return false;
      const generic = this.host.tables.typing.rec(t as ClassType).generic;
      if (generic === undefined || generic.name !== p.name) return false;
      let args: Type[] = [];
      for (const a of generic.args) args.push(a);
      if (args.length !== p.args.length) return false;
      for (let i: usize = 0; i < p.args.length; i++)
        if (!this.matches(p.args[i]!, args[i]!, found)) return false;
      return true;
    }
    if (p.kind === "function") {
      const any = p.params.length === 1 && anyArgs(p.params[0]!);
      for (const q of p.params)
        if (!any && q.rest)
          throw unsupported("unsupported.restParametersOtherThanArgsAny", q);
      if (kind !== "function" && kind !== "closure") return false;
      let params: Type[] = [];
      let returns: Type;
      const record = this.host.tables.typing.rec(
        t as FunctionType | ClosureType,
      );
      for (const x of record.params) params.push(x);
      returns = record.returns;
      if (!any && p.params.length !== params.length) return false;
      // A parameter fits the other way round: the function must take what the pattern passes.
      if (!any) {
        for (let i: usize = 0; i < p.params.length; i++) {
          const q: Ref<Param> = p.params[i]!;
          if (q.type !== undefined && inferNames(q.type).size > 0) {
            if (!this.matches(q.type, params[i]!, found)) return false;
            continue;
          }
          const taken = this.paramType(q);
          const comparable = this.comparable(taken, q);
          if (!this.host.tables.typing.fits(comparable, params[i]!))
            return false;
        }
      }
      return this.matches(p.returns, returns, found);
    }
    if (p.kind === "object") {
      for (const m of p.members)
        if (
          m.kind !== "property" ||
          memberName(m) === undefined ||
          m.type === undefined
        )
          throw unsupported("unsupported.membersOtherThanPropertiesInInfer", m);
      if (kind !== "object" && kind !== "class") return false;
      for (const m of p.members) {
        if (m.kind !== "property") continue;
        const name = memberName(m)!;
        const f = this.host.tables.typing.field(
          t as ClassType | ObjectType,
          name,
        );
        if (f === undefined || (f.access ?? "public") !== "public") {
          if (m.optional !== true) return false;
          continue;
        }
        const type = f.type;
        if (!this.matches(m.type!, type, found)) return false;
      }
      return true;
    }
    if (p.kind === "template" && kind === "pattern")
      throw unsupported(
        "unsupported.inferPatternsMatchedAgainstTemplateLiteral",
        p,
      );
    // A template takes a string literal's text apart; each `infer` hole is its piece of text, as
    // a literal of the type its bound asks for.
    if (p.kind === "template") {
      if (kind !== "literal") return false;
      const literal = this.host.tables.typing.rec(t as LiteralType);
      if (typeof literal.value !== "string" || literal.owner !== undefined)
        return false;
      const parts = splitTemplate(literal.value, p.quasis);
      if (parts === undefined) return false;
      for (let i: usize = 0; i < p.types.length; i++) {
        const hole: Ref<TypeNode> = p.types[i]!;
        const text = parts[i]!;
        if (hole.kind !== "infer") {
          if (inferNames(hole).size > 0)
            throw unsupported(
              "unsupported.templateLiteralHolesHoldingInferInside",
              hole,
            );
          const resolved = this.resolveType(hole);
          const comparable = this.comparable(resolved, spanOf(hole));
          if (!this.host.tables.typing.textFits(text, comparable)) return false;
          continue;
        }
        let bound: Type = "string";
        if (hole.constraint !== undefined) {
          const constraint = this.resolveType(hole.constraint);
          bound = this.comparable(constraint, spanOf(hole.constraint));
        }
        const value = inferredText(this.host.tables.typing, text, bound);
        if (value === undefined) return false;
        const prior = found.get(hole.name);
        found.set(
          hole.name,
          prior !== undefined
            ? this.host.tables.typing.unionType([prior, value])
            : value,
        );
      }
      return true;
    }
    throw unsupported(
      p.kind === "union"
        ? "unsupported.unionsHoldingInfer"
        : `${typeForm(p.kind) ?? "unsupported.theseTypes"}HoldingInfer`,
      p,
    );
  }

  // `{ [k: string]: V }`: a dictionary, whose keys are known only when the program runs.
  /** @throws {CompileError} */
  private dictionary(
    this: Mut<this>,
    index: Extract<TypeMember, { kind: "index" }>,
    members: usize,
  ): MapType {
    if (members > 1)
      throw unsupported("unsupported.indexSignaturesBesideOtherMembers", index);
    if (index.readonly)
      throw unsupported("unsupported.readonlyIndexSignatures", index);
    const key: Ref<Param> = index.params[0]!;
    const keyType =
      key.type !== undefined ? this.resolveType(key.type) : undefined;
    const keyAt: Span =
      key.type !== undefined
        ? spanOf(key.type)
        : { start: key.start, end: key.end };
    if (keyType !== "string")
      throw catalogued(
        "E0116",
        keyType !== undefined &&
          isInteger(this.host.tables.typing.lower(keyType))
          ? "resolve.indexSignatureIntegerKey"
          : "resolve.indexSignatureKey",
        [],
        keyAt.start,
        keyAt.end,
      );
    const value = this.resolveType(index.type);
    return collection(
      this.host.tables.typing,
      "string",
      value,
      false,
      index,
      true,
    );
  }

  /** @throws {CompileError} */
  private member(this: Mut<this>, m: Ref<TypeMember>): Field {
    if (m.kind !== "property") throw unsupported(MEMBER_FORMS.get(m.kind)!, m);
    if (typeof m.name !== "string") throw symbolKey(m.name);
    if (m.type === undefined)
      throw catalogued(
        "E0104",
        "resolve.propertyImplicitAny",
        [m.name],
        m.start,
        m.end,
      );
    // An object may leave out an optional property, which is then empty; one spelled
    // `T | undefined` may be left out too, and printing and JSON leave it out while empty.
    let f: Field;
    const boxed = this.boxedField(m.type!);
    const held: Type | undefined =
      boxed === undefined
        ? undefined
        : boxed.empty
          ? this.host.tables.typing.unionType([boxed.type, "null"])
          : boxed.type;
    if (m.optional) {
      const member = held !== undefined ? held : this.unionMember(m.type!);
      f = this.host.tables.typing.optionalField(m.name, member);
    } else if (spellsUndefined(m.type))
      f = {
        name: m.name,
        type: held !== undefined ? held : this.resolveType(m.type!),
        optional: "undefined",
      };
    else
      f = {
        name: m.name,
        type: held !== undefined ? held : this.resolveType(m.type!),
      };
    let out = copyField(f);
    out.type = storable(this.host.tables.typing, f.type, m);
    if (m.readonly) out.readonly = true;
    return out;
  }
}

// Thrown inside a conditional whose extends side holds a placeholder of the generic alias being
// checked, and caught by that conditional, which then can't pick a branch.
// A run of decimal digits, with an optional leading '-', as the integer it writes.
function digitsOf(text: string): bigint {
  let n = 0n;
  const negative = text.startsWith("-");
  for (let i: usize = negative ? 1 : 0; i < text.length; i++)
    n = n * 10n + BigInt(text.charCodeAt(i) - 48);
  return negative ? -n : n;
}

function copyTypes(list: Ref<Type[]>): Type[] {
  let out: Type[] = [];
  for (const x of list) out.push(x);
  return out;
}

function copyStrings(list: Ref<string[]>): string[] {
  let out: string[] = [];
  for (const x of list) out.push(x);
  return out;
}

function copyInstance(made: Ref<EnumInstance>): EnumInstance {
  let variants = new Map<string, VariantType>();
  for (const [name, v] of made.variants) variants.set(name, v);
  return { type: made.type, variants };
}

// Whether a comptime parameter's type has values that compare, so an instance can be made per
// value: integers, booleans, strings, literals and unions of them.
function keyed(typing: Ref<Typing>, t: Type): boolean {
  if (isInteger(t) || t === "boolean" || t === "string") return true;
  if (typeof t === "string") return false;
  const k = typing.rec(t);
  if (k.kind === "literal") return true;
  if (k.kind !== "union") return false;
  for (const m of k.members) if (!keyed(typing, m)) return false;
  return true;
}

function kindOf(typing: Ref<Typing>, t: Type | undefined): string | undefined {
  return t === undefined || typeof t === "string"
    ? undefined
    : typing.kindOf(t);
}

// Whether a parameter is written `...args: any[]` or `...args: unknown[]`.
function anyArgs(p: Ref<Param>): boolean {
  return (
    p.rest &&
    p.type !== undefined &&
    p.type.kind === "array" &&
    p.type.element.kind === "ref" &&
    ["any", "unknown"].includes(p.type.element.name)
  );
}

// The handle type a built-in name taking no type arguments is.
function blockNamed(name: string): BlockRecord["which"] | undefined {
  if (name === "Semaphore") return "Semaphore";
  if (name === "Permit") return "Permit";
  if (name === "AbortController") return "AbortController";
  if (name === "AbortSignal") return "AbortSignal";
  if (name === "TaskGroup") return "TaskGroup";
  if (name === "TcpListener") return "TcpListener";
  if (name === "TcpStream") return "TcpStream";
  if (name === "UnixListener") return "UnixListener";
  if (name === "UnixStream") return "UnixStream";
  if (name === "UdpSocket") return "UdpSocket";
  if (name === "JsValue") return "JsValue";
  return undefined;
}

// The kind of interior a built-in name makes.
function interiorNamed(name: string): InteriorRecord["which"] {
  if (name === "Atomic") return "Atomic";
  if (name === "Lock") return "Lock";
  if (name === "RwLock") return "RwLock";
  return "Cell";
}

// The primitive type a built-in name is, `number` being `f64`.
const PRIMITIVES: Type[] = [
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "usize",
  "f32",
  "f64",
  "boolean",
  "void",
  "string",
  "bigint",
  "symbol",
];
function primitiveNamed(name: string): Type {
  if (name === "number") return "f64";
  for (const p of PRIMITIVES) if (p === name) return p;
  return "never";
}

// Whether a parameter is a method's `this`.
function isThisParam(p: Ref<Param>): boolean {
  return p.pattern.kind === "ident" && p.pattern.name === "this";
}

// An interface's `get x(): T` is the readonly property `x: T`, which a class getter or a public
// field satisfies and `Dyn` reads through the getter; a setter has no meaning there yet.
/** @throws {CompileError} */
function getterAsField(
  m: Ref<Extract<TypeMember, { kind: "get" | "set" }>>,
): TypeMember {
  if (m.kind === "set") throw unsupported("unsupported.settersInInterfaces", m);
  if (typeof m.name !== "string") throw symbolKey(m.name);
  if (m.returns === undefined)
    throw catalogued(
      "E0104",
      "resolve.getterImplicitAny",
      [m.name],
      m.start,
      m.end,
    );
  return {
    id: m.id,
    kind: "property",
    name: m.name,
    optional: false,
    readonly: true,
    type: cloneTypeNode(m.returns),
    start: m.start,
    end: m.end,
  };
}

// The name a member is written with, when it is a string.
function memberName(m: Ref<TypeMember>): string | undefined {
  if (
    m.kind !== "property" &&
    m.kind !== "method" &&
    m.kind !== "get" &&
    m.kind !== "set"
  )
    return undefined;
  const name: Ref<PropertyName> = m.name;
  if (typeof name === "string") return name;
  return undefined;
}

// Where a node is, as a span of its own.
function spanOf(n: Ref<TypeNode>): Span {
  return { start: n.start, end: n.end };
}

function cloneInterface(i: Ref<Interface>): Interface {
  const copy = cloneStmt(i);
  if (copy.kind === "interface") return copy;
  return cloneInterface(i);
}

// The bindings of `a`, then of `b` over them.
function scopes(
  a: Ref<Map<string, Type>>,
  b: Ref<Map<string, Type>>,
): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [name, t] of a) out.set(name, t);
  for (const [name, t] of b) out.set(name, t);
  return out;
}

// Each type parameter bound to its argument.
function paramBindings(
  params: Ref<TypeParam[]>,
  args: Ref<Type[]>,
): Map<string, Type> {
  let out = new Map<string, Type>();
  for (let i: usize = 0; i < params.length; i++)
    out.set(params[i]!.name, args[i]!);
  return out;
}

class Open {
  readonly param: ParamType;
  constructor(param: ParamType) {
    this.param = param;
  }
}

// The literal an `infer` hole's text stands for under its bound: an i64 literal or another
// integer type for an integer's text, a boolean literal, a float type, or the text itself, the
// first of these the bound takes; or nothing when the bound takes none.
function inferredText(
  typing: Mut<Typing>,
  text: string,
  bound: Type,
): Type | undefined {
  const b = typeof bound === "string" ? undefined : typing.rec(bound);
  const members = b?.kind === "union" ? b.members : [bound];
  // A bound taking any string keeps the text as written, as TypeScript does.
  if (members.includes("string")) return typing.literalType(text);
  let candidates: Type[] = [];
  for (const m of members) {
    if (m === "i64" && typing.textFits(text, m))
      candidates.push(typing.literalType(digitsOf(text)));
    else if ((isInteger(m) || isFloat(m)) && typing.textFits(text, m))
      candidates.push(m);
    else if (m === "boolean" && typing.textFits(text, m))
      candidates.push(typing.literalType(text === "true"));
  }
  candidates.push(typing.literalType(text));
  return candidates.find((c) => typing.fits(c, bound));
}

// The names a type pattern declares with `infer`.
function inferNames(t: Ref<TypeNode>): Set<string> {
  let names = new Set<string>();
  walkWhile({ of: "typeNode", node: t }, (n) => {
    if (n.of !== "typeNode" || n.node.kind !== "infer") return true;
    names.add(n.node.name);
    return false;
  });
  return names;
}

// A field both sides of `&` declare keeps its type, merging nested object types; other types
// conflict, since no value could have both. It is readonly only when both sides say so, as in
// TypeScript.
/** @throws {CompileError} */
function merged(
  typing: Mut<Typing>,
  a: ObjectType,
  b: ObjectType,
  from: Ref<Span>,
  to: Ref<Span>,
): ObjectType {
  // Each side's fields in the order it declares them, so JSON writes the keys as written.
  let mine: Field[] = [];
  const ours = typing.rec(a);
  for (const f of ours.fields) mine.push(copyField(f));
  let fields = typing.inDeclaredOrder(a, mine);
  let given: Field[] = [];
  const theirs = typing.rec(b);
  for (const f of theirs.fields) given.push(copyField(f));
  const others = typing.inDeclaredOrder(b, given);
  for (let k: usize = 0; k < others.length; k++) {
    const f = copyField(others[k]!);
    let i: usize | undefined = undefined;
    for (let j: usize = 0; j < fields.length; j++)
      if (i === undefined && fields[j]!.name === f.name) i = j;
    if (i === undefined) {
      fields.push(f);
      continue;
    }
    const g = copyField(fields[i]!);
    const x = objectTypeOf(typing, g.type);
    const y = objectTypeOf(typing, f.type);
    const both = g.readonly === true && f.readonly === true;
    // A side where the field is optional gives way to one where it's required, as in
    // `Partial<T> & Pick<T, "id">`.
    const gRequired = g.optional !== undefined && f.optional === undefined;
    const fRequired = f.optional !== undefined && g.optional === undefined;
    if (gRequired || fRequired) {
      let required: Field;
      let other: Field;
      if (gRequired) {
        required = copyField(f);
        other = copyField(g);
      } else {
        required = copyField(g);
        other = copyField(f);
      }
      if (typing.fits(required.type, other.type)) {
        let kept: Field = { name: required.name, type: required.type };
        if (required.access !== undefined) kept.access = required.access;
        if (required.optional !== undefined) kept.optional = required.optional;
        if (both) kept.readonly = true;
        fields[i] = kept;
        continue;
      }
    }
    // A side met while an alias it reaches was still being made holds that alias as a recursive
    // type, where the other holds the finished type: one type either way, kept as the finished one.
    const finished =
      g.type !== f.type &&
      settled(typing, g.type) &&
      settled(typing, f.type) &&
      typing.unfolded(g.type) === typing.unfolded(f.type)
        ? typing.unfolded(f.type)
        : undefined;
    if (
      g.type !== f.type &&
      finished === undefined &&
      !(x !== undefined && y !== undefined)
    ) {
      throw catalogued(
        "E0114",
        "resolve.intersectionPropertyTypes",
        [f.name, typing.show(g.type), typing.show(f.type)],
        from.start,
        to.end,
      );
    }
    const type =
      x !== undefined && y !== undefined
        ? merged(typing, x, y, from, to)
        : (finished ?? f.type);
    let field: Field = { name: f.name, type };
    if (both) field.readonly = true;
    if (g.optional !== undefined && f.optional !== undefined)
      field.optional = f.optional;
    fields[i] = field;
  }
  return typing.objectType(fields, true);
}

// Whether a distributed intersection combination has two sides whose shared literal discriminant
// property is disjoint, making that combination impossible.
function comboDisjoint(typing: Ref<Typing>, combo: Ref<ObjectType[]>): boolean {
  for (let i: usize = 0; i < combo.length; i++) {
    for (let j: usize = i + 1; j < combo.length; j++) {
      if (disjointLiterals(typing, combo[i]!, combo[j]!)) return true;
    }
  }
  return false;
}

function disjointLiterals(
  typing: Ref<Typing>,
  a: ObjectType,
  b: ObjectType,
): boolean {
  const ra = typing.recRef(a);
  const rb = typing.recRef(b);
  if (ra.kind !== "object" || rb.kind !== "object") return false;
  for (const fa of ra.fields) {
    const la = literalParts(typing, fa.type);
    if (la === undefined) continue;
    for (const fb of rb.fields) {
      if (fb.name !== fa.name) continue;
      const lb = literalParts(typing, fb.type);
      if (lb === undefined) continue;
      let shared = false;
      for (const x of la)
        if (lb.includes(x)) {
          shared = true;
          break;
        }
      if (!shared) return true;
    }
  }
  return false;
}

function literalParts(typing: Ref<Typing>, t: Type): Type[] | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.recRef(t);
  if (r.kind === "literal") return [t];
  if (r.kind === "union" && r.members.length > 0) {
    let parts: Type[] = [];
    for (const m of r.members) {
      if (typeof m === "string" || typing.kindOf(m) !== "literal")
        return undefined;
      parts.push(m);
    }
    return parts;
  }
  return undefined;
}

// A type, when it is an object type.
function objectTypeOf(typing: Ref<Typing>, t: Type): ObjectType | undefined {
  if (typeof t === "string") return undefined;
  return typing.kindOf(t) === "object" ? (t as ObjectType) : undefined;
}

// Whether every recursive type `t` is, or holds as a union member, knows the type it stands for.
function settled(typing: Ref<Typing>, t: Type): boolean {
  const r = typing.recOf(t);
  const parts = r?.kind === "union" ? r.members : [t];
  return parts.every((m) => {
    const p = typing.recOf(m);
    return p?.kind !== "recursive" || p.of !== "never";
  });
}

// What each other kind of type is called when it can't be a side of `&`.
const SIDE_FORMS = new Map<string, string>([
  ["pattern", "unsupported.intersectionsWithTemplateLiteralTypes"],
  ["brand", "unsupported.intersectionsWithBrands"],
  ["class", "unsupported.intersectionsWithClasses"],
  ["param", "unsupported.intersectionsWithTypeParameters"],
  ["union", "unsupported.intersectionsWithUnions"],
  ["ref", "unsupported.intersectionsWithReferences"],
  ["closure", "unsupported.intersectionsWithFunctions"],
  ["function", "unsupported.intersectionsWithFunctionTypes"],
  ["array", "unsupported.intersectionsWithArrays"],
  ["fixed", "unsupported.intersectionsWithFixedArrays"],
  ["map", "unsupported.intersectionsWithMapsAndSets"],
  ["variant", "unsupported.intersectionsWithEnumMembers"],
  ["generator", "unsupported.intersectionsWithGenerators"],
  ["pointer", "unsupported.intersectionsWithRawPointers"],
  ["future", "unsupported.intersectionsWithPromises"],
  ["handle", "unsupported.intersectionsWithJoinHandles"],
  ["interior", "unsupported.intersectionsWithInteriors"],
  ["shared", "unsupported.intersectionsWithSharedValues"],
  ["block", "unsupported.intersectionsWithSemaphoresAndChannels"],
  ["dyn", "unsupported.intersectionsWithDynValues"],
  ["regex", "unsupported.intersectionsWithRegexes"],
  ["recursive", "unsupported.intersectionsWithRecursiveTypes"],
  ["unknown", "unsupported.intersectionsWithUnknown"],
]);

const I64_MAX = (1n << 63n) - 1n;

// An `Atomic<T>`, `Lock<T>` or `Cell<T>` holding a T it can hold: an Atomic, an integer or a
// boolean, which the processor changes in one step.
/** @throws {CompileError} */
export function interior(
  typing: Mut<Typing>,
  which: InteriorRecord["which"],
  given: Type,
  at: Ref<Span>,
): InteriorType {
  unboxedClosure(typing, given, at);
  const of = typing.heldArgument(given);
  const held = typing.lower(of);
  if (which === "Atomic" && (held === "i128" || held === "u128")) {
    throw catalogued(
      "E0116",
      "resolve.atomicWide",
      [typing.show(of)],
      at.start,
      at.end,
    );
  }
  if (
    which === "Atomic" &&
    held !== "boolean" &&
    !isInteger(held) &&
    !(typeof held !== "string" && typing.kindOf(held) === "param")
  ) {
    throw catalogued(
      "E0116",
      "resolve.atomicKind",
      [typing.show(of)],
      at.start,
      at.end,
    );
  }
  if (typing.holdsRef(of))
    throw catalogued(
      "E0801",
      "resolve.holdsReference",
      [which, typing.show(of)],
      at.start,
      at.end,
    );
  // Its methods take and give its value as lowered, which would let a plain string in.
  if (typing.holdsPattern(of))
    throw unsupported(
      "unsupported.templateLiteralPatternTypesInNamedValues",
      at,
      [which],
    );
  abstractless(typing, of, `'${which}'`, at);
  return typing.interiorType(which, of);
}

// What only describes values, an interface (a written `Promise<T>` or `Generator<T>` is one) or a
// function type, can't be held where its value is laid out once for every use, as a channel, a
// shared value and a lock hold theirs.
/** @throws {CompileError} */
function abstractless(
  typing: Mut<Typing>,
  of: Type,
  holder: string,
  at: Ref<Span>,
) {
  const lowered = typing.lower(of);
  let found: Type | undefined = undefined;
  for (const u of typing.partsOf(lowered))
    if (
      found === undefined &&
      typeof u !== "string" &&
      ["interface", "function"].includes(typing.kindOf(u))
    )
      found = u;
  if (found !== undefined)
    throw catalogued(
      "E0801",
      "resolve.holdsAbstract",
      [holder, typing.show(found)],
      at.start,
      at.end,
    );
}

// A `shared<T>` holding a T every thread may use at once: nothing in it borrows, points
// unchecked, or changes without a lock.
/** @throws {CompileError} */
export function shareable(
  typing: Mut<Typing>,
  given: Type,
  at: Ref<Span>,
): SharedType {
  unboxedClosure(typing, given, at);
  const of = typing.heldArgument(given);
  const held = typing.lower(of);
  abstractless(typing, of, "a 'shared' value", at);
  let blocker: Type | undefined = undefined;
  for (const u of typing.partsOf(held))
    if (blocker === undefined && unlocked(typing, u)) blocker = u;
  if (typing.holdsHandle(held))
    throw catalogued("E0303", "resolve.sharedJoinHandle", [], at.start, at.end);
  if (blocker !== undefined) {
    const kind = kindOf(typing, blocker);
    const key =
      rustClassOf(typing, blocker)?.local === true
        ? "resolve.sharedLocal"
        : kind === "interior"
          ? "resolve.sharedInterior"
          : kind === "pointer"
            ? "resolve.sharedPointer"
            : kind === "shared"
              ? "resolve.sharedCounted"
              : "resolve.sharedBorrow";
    throw catalogued("E0303", key, [typing.show(blocker)], at.start, at.end);
  }
  return typing.sharedType(of);
}

// An `Rc<T>` or `Weak<T>`: one thread's counted handle, whose T every clone reads in place, so
// it can't borrow from one of them or hold a task's result one of them could await.
/** @throws {CompileError} */
export function counted(
  typing: Mut<Typing>,
  given: Type,
  which: "Rc" | "Weak",
  at: Ref<Span>,
): SharedType {
  unboxedClosure(typing, given, at);
  const of = typing.heldArgument(given);
  abstractless(typing, of, `an '${which}'`, at);
  if (typing.holdsRef(of))
    throw catalogued(
      "E0801",
      "resolve.countedReference",
      [which, typing.show(of)],
      at.start,
      at.end,
    );
  const lowered = typing.lower(of);
  if (typing.holdsHandle(lowered))
    throw catalogued(
      "E0303",
      "resolve.countedJoinHandle",
      [which],
      at.start,
      at.end,
    );
  return typing.sharedType(of, which);
}

// A `Channel<T>` carrying values from one task to another: nothing in them borrows, points
// unchecked, or changes without a lock.
/** @throws {CompileError} */
export function channel(
  typing: Mut<Typing>,
  given: Type,
  at: Ref<Span>,
): BlockType {
  unboxedClosure(typing, given, at);
  const of = typing.heldArgument(given);
  const held = typing.lower(of);
  const h = typeof held === "string" ? undefined : typing.rec(held);
  if (
    (h?.kind === "union" && h.members.includes("null")) ||
    held === "null" ||
    held === "void"
  ) {
    throw catalogued(
      "E0116",
      "resolve.channelNull",
      [typing.show(held)],
      at.start,
      at.end,
    );
  }
  abstractless(typing, of, "a 'Channel'", at);
  const lowered = typing.lower(of);
  let blocker: Type | undefined = undefined;
  for (const u of typing.partsOf(lowered))
    if (blocker === undefined && unlocked(typing, u)) blocker = u;
  if (blocker !== undefined) {
    const kind = kindOf(typing, blocker);
    const key =
      rustClassOf(typing, blocker)?.local === true
        ? "resolve.channelLocal"
        : kind === "interior"
          ? "resolve.channelInterior"
          : kind === "pointer"
            ? "resolve.channelPointer"
            : kind === "shared"
              ? "resolve.channelCounted"
              : "resolve.channelBorrow";
    throw catalogued("E0303", key, [typing.show(blocker)], at.start, at.end);
  }
  return typing.blockType("Channel", of);
}

// What keeps a value from moving to another thread: a reference, which borrows from the
// thread that made it, a raw pointer, which nothing checks, a Cell, which changes unlocked, or
// an Rc or a Weak, whose counts do.
export function unsentPart(typing: Ref<Typing>, t: Type): Type | undefined {
  let seen = new TypeSet<Type>();
  return unsentIn(typing, t, seen);
}

function unsentIn(
  typing: Ref<Typing>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): Type | undefined {
  // A type holding itself is looked into once.
  if (typeof t === "string" || seen.has(t)) return undefined;
  seen.add(t);
  const r = typing.rec(t);
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    (r.kind === "interior" && r.which === "Cell") ||
    (r.kind === "shared" && r.which !== "shared") ||
    (r.kind === "dyn" && typing.borrowing.has(r.of))
  )
    return t;
  // A Rust type is Send, which the shim asserts, unless it is `@rust.local`.
  const rust = rustClassOf(typing, t);
  if (rust !== undefined) return rust.local ? t : undefined;
  let parts: Type[] = [];
  if (r.kind === "interior") parts.push(r.of);
  else if (r.kind === "future" || r.kind === "generator") {
    for (const f of r.params) parts.push(f.type);
    // What an async generator's `next(x)` sends waits in its frame for the `yield` to take it.
    if (r.kind === "generator" && r.sends !== undefined) parts.push(r.sends);
  } else if (r.kind === "union") for (const m of r.members) parts.push(m);
  else if (r.kind === "array" || r.kind === "fixed") parts.push(r.element);
  else if (r.kind === "map") {
    parts.push(r.key);
    parts.push(r.value);
  } else if (r.kind === "class" && r.base !== undefined) {
    parts.push(r.base);
    for (const f of r.fields) parts.push(f.type);
  } else for (const f of typing.fieldsOf(t)) parts.push(f.type);
  for (const part of parts) {
    const found = unsentIn(typing, part, seen);
    if (found !== undefined) return found;
  }
  return undefined;
}

// Whether a part of a value can't cross to another thread: a reference, a raw pointer, a Cell,
// an Rc or a Weak.
function unlocked(typing: Ref<Typing>, u: Type): boolean {
  if (typeof u === "string") return false;
  const r = typing.rec(u);
  return (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    (r.kind === "interior" && r.which === "Cell") ||
    (r.kind === "shared" && r.which !== "shared") ||
    (r.kind === "class" && r.rust?.local === true)
  );
}

const ITERATORS = [
  "Iterator",
  "IterableIterator",
  "Iterable",
  "AsyncIterator",
  "AsyncIterableIterator",
];

const INTEGER_NAMES = [
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "usize",
];
const REFINEMENTS = ["Range", "MinLength", "MaxLength"];
const BUILT_IN_TYPES = new Set([
  ...SIMD_TYPES.keys(),
  ...SIMD_MASKS.keys(),
  "Map",
  "Set",
  "ReadonlyArray",
  "ReadonlyMap",
  "ReadonlySet",
  ...INTEGER_NAMES,
  "f32",
  "f64",
  "boolean",
  "void",
  "number",
  "string",
  "bigint",
  "Ref",
  "Mut",
  "Lifetime",
  "Option",
  "Generator",
  "AsyncGenerator",
  "Promise",
  "JoinHandle",
  "Ptr",
  "MutPtr",
  "Atomic",
  "Lock",
  "RwLock",
  "Cell",
  "shared",
  "Rc",
  "Weak",
  "Semaphore",
  "Permit",
  "Channel",
  "AbortController",
  "AbortSignal",
  "TaskGroup",
  "TcpListener",
  "TcpStream",
  "UnixListener",
  "UnixStream",
  "UdpSocket",
  "JsValue",
  "Dyn",
  "RegExp",
  "null",
  "undefined",
  "unknown",
]);

// The message rejecting each kind of object type member besides a property, by its key.
const MEMBER_FORMS = new Map<string, string>([
  ["method", "unsupported.methodsInObjectTypes"],
  ["call", "unsupported.callSignatures"],
  ["construct", "unsupported.constructSignatures"],
  ["index", "unsupported.indexSignatures"],
  ["get", "unsupported.accessorsInObjectTypes"],
  ["set", "unsupported.accessorsInObjectTypes"],
]);

// Fields with their source spans, checked for a name given twice.
/** @throws {CompileError} */
export function fields(list: Field[], at: Ref<Span[]>): Field[] {
  for (let i: usize = 0; i < list.length; i++) {
    for (let k: usize = 0; k < i; k++)
      if (list[k]!.name === list[i]!.name)
        throw catalogued(
          "E0402",
          "expr.duplicateProperty",
          [list[i]!.name],
          at[i]!.start,
          at[i]!.end,
        );
  }
  return list;
}

// What resolving a type parameter's bound needs: the program's types, and a type resolved in a
// scope of type parameters.
export interface BoundResolver {
  tables: Tables;
  /** @throws {CompileError} */
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type;
}

type FlatTupleItem =
  | {
      kind: "elem";
      type: Type;
      optional: boolean;
      start: usize;
      end: usize;
    }
  | { kind: "rest"; element: Type; start: usize; end: usize };

// Whether `t` is valid as a rest parameter's type: an array, a tuple, or a type parameter
// constrained to an array, readonly array, or tuple.
function isRestParamType(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  if (typing.isTuple(t)) return true;
  const r = typing.rec(t);
  if (r.kind === "array") return true;
  if (r.kind === "param") {
    if (r.concrete !== undefined && r.within !== true)
      return isRestParamType(typing, r.concrete);
    if (r.within === true && r.concrete !== undefined) {
      if (isRestParamType(typing, r.concrete)) return true;
      const cr = typing.recOf(r.concrete);
      return (
        cr?.kind === "ref" &&
        !cr.mutable &&
        typing.recOf(cr.to)?.kind === "array"
      );
    }
    if (r.bound !== undefined) return isRestParamType(typing, r.bound);
  }
  return false;
}

// A bound naming values rather than members: a primitive, literal, pattern or brand, an array or
// readonly array (for variadic tuple constraints), or a union with no interface or type parameter in it.
function valueBound(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return t !== "void" && t !== "never";
  const r = typing.rec(t);
  if (r.kind === "union") {
    for (const m of r.members) {
      const mr = typing.recOf(m);
      if (mr !== undefined && (mr.kind === "interface" || mr.kind === "param"))
        return false;
    }
    return true;
  }
  if (r.kind === "array") return true;
  if (r.kind === "ref" && !r.mutable && typing.recOf(r.to)?.kind === "array")
    return true;
  return r.kind === "literal" || r.kind === "pattern" || r.kind === "brand";
}

// A bound is an interface or an object type, offering its members, or a type naming values, as
// `K extends "a" | "b"` does. Classes are nominal and embed rather than subclass, so a class
// bound could only ever mean that one class. Each bound is resolved with `around` in scope and the
// parameters before it. In an instance, each parameter also holds the concrete type `concrete`
// gives it.
// A class's, an interface's or an alias's parameters may carry variance annotations, which
// `checkVariance` checks and which change nothing else.
/** @throws {CompileError} */
export function placeholders<R extends BoundResolver>(
  r: Mut<R>,
  params: Ref<TypeParam[]>,
  around: Map<string, Type> | undefined,
  concrete: Map<string, Type> | undefined,
  variance = false,
): Map<string, Type> {
  let scope = new Map<string, Type>();
  let defaulted = false;
  for (const p of params) {
    if (p.modifiers.includes("const") && variance)
      throw catalogued("E0801", "resolve.constTypeParam", [], p.start, p.end);
    const variant = p.modifiers.find((m) => m !== "const");
    if (variant !== undefined && !variance)
      throw catalogued(
        "E0106",
        "resolve.varianceMisplaced",
        [variant],
        p.start,
        p.end,
      );
    if (p.default !== undefined) defaulted = true;
    else if (defaulted)
      throw catalogued(
        "E0106",
        "resolve.requiredTypeParamAfterDefault",
        [p.name],
        p.start,
        p.end,
      );
    let bound: ObjectType | InterfaceType | undefined = undefined;
    let within: Type | undefined = undefined;
    if (p.constraint !== undefined) {
      let seen = new Map<string, Type>();
      if (around !== undefined) for (const [n, t] of around) seen.set(n, t);
      for (const [n, t] of scope) seen.set(n, t);
      // A bound such as `keyof T` over another parameter is known only per instance; the
      // definition's placeholder goes unbounded, and each instance checks the bound.
      let t: Type = "never";
      try {
        t = r.resolveIn(seen, p.constraint);
      } catch (e) {
        if (!(e instanceof CompileError) || !perInstance(e)) throw e;
        const unbound =
          concrete !== undefined ? concrete.get(p.name) : undefined;
        scope.set(
          p.name,
          unbound !== undefined
            ? unbound
            : r.tables.typing.typeParameter(p.name, undefined, undefined),
        );
        continue;
      }
      const kind =
        typeof t === "string" ? undefined : r.tables.typing.kindOf(t);
      // Read where the checker stands in for a type known only per instance, as a call inferring
      // its callee's type arguments does, the bound is that stand-in, and is checked per instance.
      if (perInstanceStandIn(r.tables.typing, t)) {
        const unbound =
          concrete !== undefined ? concrete.get(p.name) : undefined;
        scope.set(
          p.name,
          unbound !== undefined
            ? unbound
            : r.tables.typing.typeParameter(p.name, undefined, undefined),
        );
        continue;
      }
      // `T extends Conn & Closeable`: each instance checks its argument is the class, which gives
      // the layout; the body uses what the interface declares.
      if (kind === "class" && p.constraint.kind === "intersection") {
        let sides: Type[] = [];
        for (const n of p.constraint.types) {
          const side = r.resolveIn(seen, n);
          const k =
            typeof side === "string" ? undefined : r.tables.typing.kindOf(side);
          if (k === "interface" || k === "object") sides.push(side);
        }
        if (sides.length !== 1)
          throw unsupported(
            "unsupported.boundsIntersectingClassWithMoreThan",
            p.constraint,
          );
        bound = sides[0]! as ObjectType | InterfaceType;
      } else if (kind === "interface" || kind === "object")
        bound = t as ObjectType | InterfaceType;
      else if (valueBound(r.tables.typing, t)) within = t;
      else
        throw catalogued(
          "E0107",
          "resolve.boundKind",
          [r.tables.typing.show(t)],
          p.constraint.start,
          p.constraint.end,
        );
    }
    const stands = concrete !== undefined ? concrete.get(p.name) : undefined;
    scope.set(
      p.name,
      stands !== undefined
        ? r.tables.typing.wrapped(p.name, bound, stands, within)
        : r.tables.typing.typeParameter(p.name, bound, within),
    );
  }
  return scope;
}

// Minimum required argument count for an interface method, or undefined when all parameters are required.
function leastMethodArgs(params: Ref<Param[]>, skip: usize): usize | undefined {
  let least: usize = 0;
  let count: usize = 0;
  for (let k: usize = skip; k < params.length; k++) {
    count++;
    if (!params[k]!.optional) least = count;
  }
  return least < count ? least : undefined;
}

// A use of a type parameter against its variance annotation: one marked `out` may only be used
// where values come out, such as a field or a return type, and one marked `in` only where they go
// in, such as a parameter, as TypeScript's annotations promise. A function's parameters and
// `keyof` turn a position around, and a type parameter of the same name declared inside hides the
// marked one. Each root is a member or type, read as an output position.
/** @throws {CompileError} */
export function checkVariance(
  params: Ref<TypeParam[]>,
  roots: Ref<AnyNode[]>,
): void {
  let marks = new Map<string, boolean>();
  for (const p of params) {
    const isIn = p.modifiers.includes("in");
    if (isIn !== p.modifiers.includes("out")) marks.set(p.name, !isIn);
  }
  if (marks.size === 0) return;
  let found: Misplaced = { error: undefined };
  for (const n of roots) varianceIn(reborrowNode(n), true, marks, found);
  if (found.error !== undefined) throw found.error;
}

type Misplaced = { error: CompileError | undefined };

function varianceIn(
  n: AnyNode,
  out: boolean,
  marks: Ref<Map<string, boolean>>,
  found: Mut<Misplaced>,
): void {
  if (found.error !== undefined) return;
  if (n.of === "typeNode" && n.node.kind === "ref") {
    const mark = marks.get(n.node.name);
    if (mark !== undefined && mark !== out) {
      const name = n.node.name;
      found.error = catalogued(
        "E0106",
        mark ? "resolve.varianceOut" : "resolve.varianceIn",
        [name],
        n.node.start,
        n.node.end,
      );
      return;
    }
  }
  if (
    n.of === "typeNode" &&
    n.node.kind === "operator" &&
    n.node.op === "keyof"
  ) {
    varianceIn({ of: "typeNode", node: n.node.type }, !out, marks, found);
    return;
  }
  if (n.of === "typeNode" && n.node.kind === "function") {
    signatureVariance(
      n.node.typeParams,
      n.node.params,
      n.node.returns,
      out,
      marks,
      found,
    );
    return;
  }
  if (
    n.of === "typeMember" &&
    (n.node.kind === "method" ||
      n.node.kind === "call" ||
      n.node.kind === "construct")
  ) {
    signatureVariance(
      n.node.typeParams,
      n.node.params,
      n.node.returns,
      out,
      marks,
      found,
    );
    return;
  }
  if (
    n.of === "typeMember" &&
    (n.node.kind === "get" || n.node.kind === "set")
  ) {
    signatureVariance([], n.node.params, n.node.returns, out, marks, found);
    return;
  }
  if (n.of === "classMember") {
    // Static members and the constructor aren't part of an instance's type.
    if (n.node.modifiers.includes("static")) return;
    if (n.node.kind === "field" && n.node.type !== undefined)
      varianceIn({ of: "typeNode", node: n.node.type }, out, marks, found);
    if (n.node.kind === "method")
      signatureVariance(
        n.node.typeParams,
        n.node.params,
        n.node.returnType,
        out,
        marks,
        found,
      );
    if (n.node.kind === "get" || n.node.kind === "set")
      signatureVariance(
        [],
        n.node.params,
        n.node.returnType,
        out,
        marks,
        found,
      );
    if (n.node.kind === "index")
      varianceIn({ of: "typeNode", node: n.node.type }, out, marks, found);
    return;
  }
  forEachChild(n, (c) => {
    varianceIn(c, out, marks, found);
  });
}

function signatureVariance(
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returns: Ref<TypeNode | undefined>,
  out: boolean,
  marks: Ref<Map<string, boolean>>,
  found: Mut<Misplaced>,
): void {
  let inner = new Map<string, boolean>();
  for (const [name, mark] of marks)
    if (!typeParams.some((p) => p.name === name)) inner.set(name, mark);
  for (const p of params)
    if (p.type !== undefined)
      varianceIn({ of: "typeNode", node: p.type }, !out, inner, found);
  if (returns !== undefined)
    varianceIn({ of: "typeNode", node: returns }, out, inner, found);
}

// Type arguments left off the end take their parameters' defaults, each resolved with the
// parameters before it bound, as `<T, U = T[]>` reads. Unchanged when one left off has none, so
// the caller reports the count.
/** @throws {CompileError} */
export function withDefaults<R extends BoundResolver>(
  r: Mut<R>,
  params: Ref<TypeParam[]>,
  args: Ref<Type[]>,
  around: Ref<Map<string, Type>> | undefined,
): Type[] {
  let out: Type[] = [];
  for (const a of args) out.push(a);
  if (args.length >= params.length) return out;
  for (let i = args.length; i < params.length; i++)
    if (params[i]!.default === undefined) return out;
  let scope = new Map<string, Type>();
  if (around !== undefined) for (const [n, t] of around) scope.set(n, t);
  for (let i: usize = 0; i < params.length; i++) {
    if (i >= out.length) {
      const d = r.resolveIn(scope, params[i]!.default!);
      out.push(r.tables.typing.heldArgument(d));
    }
    scope.set(params[i]!.name, out[i]!);
  }
  return out;
}

function fromOtherDecl(
  origins: Ref<Map<string, Set<usize>>>,
  name: string,
  declIdx: usize | undefined,
): boolean {
  if (declIdx === undefined) return false;
  const seen = origins.get(name);
  return seen !== undefined && !seen.has(declIdx);
}

function noteOrigin(
  origins: Mut<Map<string, Set<usize>>>,
  name: string,
  declIdx: usize | undefined,
): void {
  if (declIdx === undefined) return;
  const prev = origins.get(name);
  let next = prev !== undefined ? new Set<usize>([...prev]) : new Set<usize>();
  next.add(declIdx);
  origins.set(name, next);
}

function sameField(
  typing: Mut<Typing>,
  a: Ref<Field>,
  b: Ref<Field>,
): boolean {
  return (
    same(typing, a.type, b.type) &&
    a.optional === b.optional &&
    (a.readonly === true) === (b.readonly === true)
  );
}

function showField(typing: Mut<Typing>, f: Ref<Field>): string {
  let s = typing.show(f.type);
  if (f.readonly === true) s = `readonly ${s}`;
  if (f.optional !== undefined) s = `${s} (optional)`;
  return s;
}

function sameMethod(
  typing: Mut<Typing>,
  a: Ref<Method>,
  b: Ref<Method>,
): boolean {
  if (
    a.params.length !== b.params.length ||
    (a.mutable === true) !== (b.mutable === true) ||
    (a.owned === true) !== (b.owned === true) ||
    (a.omittable === true) !== (b.omittable === true) ||
    (a.rest === true) !== (b.rest === true) ||
    a.least !== b.least ||
    (a.throws === undefined) !== (b.throws === undefined) ||
    (a.generic === undefined) !== (b.generic === undefined)
  )
    return false;
  let swap: TypeMap<Type, Type> | undefined = undefined;
  if (a.generic !== undefined && b.generic !== undefined) {
    if (a.generic.names.length !== b.generic.names.length) return false;
    let map = new TypeMap<Type, Type>();
    for (let k: usize = 0; k < a.generic.own.length; k++)
      map.set(b.generic.own[k]!, a.generic.own[k]!);
    for (let k: usize = 0; k < a.generic.own.length; k++) {
      const oa = a.generic.own[k]!;
      const ob = b.generic.own[k]!;
      const ra = typeof oa === "string" ? undefined : typing.rec(oa);
      const rb = typeof ob === "string" ? undefined : typing.rec(ob);
      if (ra?.kind === "param" && rb?.kind === "param") {
        if ((ra.bound === undefined) !== (rb.bound === undefined)) return false;
        if (ra.bound !== undefined && rb.bound !== undefined) {
          const rbBound = typing.replaced(rb.bound, map);
          if (!same(typing, ra.bound, rbBound)) return false;
        }
        const va = ra.within === true ? ra.concrete : ra.among;
        const vb = rb.within === true ? rb.concrete : rb.among;
        if ((va === undefined) !== (vb === undefined)) return false;
        if (va !== undefined && vb !== undefined) {
          const vbRep = typing.replaced(vb, map);
          if (!same(typing, va, vbRep)) return false;
        }
      } else if (ra?.kind === "param" || rb?.kind === "param") {
        return false;
      } else {
        const obRep = typing.replaced(ob, map);
        if (!same(typing, oa, obRep)) return false;
      }
    }
    swap = map;
  }
  for (let k: usize = 0; k < a.params.length; k++) {
    const bp =
      swap !== undefined
        ? typing.replaced(b.params[k]!, swap)
        : b.params[k]!;
    if (!same(typing, a.params[k]!, bp)) return false;
  }
  const br =
    swap !== undefined ? typing.replaced(b.returns, swap) : b.returns;
  if (!same(typing, a.returns, br)) return false;
  if (a.throws !== undefined && b.throws !== undefined) {
    const bt =
      swap !== undefined ? typing.replaced(b.throws, swap) : b.throws;
    if (!same(typing, a.throws, bt)) return false;
  }
  return true;
}

function showMethod(typing: Mut<Typing>, m: Ref<Method>): string {
  let parts: string[] = [];
  if (m.mutable === true) parts.push("this: Mut<this>");
  else if (m.owned === true) parts.push("this: Own<this>");
  for (let k: usize = 0; k < m.params.length; k++) {
    const p = typing.show(m.params[k]!);
    const isRest = m.rest === true && k + 1 === m.params.length;
    parts.push(isRest ? `...${p}` : p);
  }
  let gen = "";
  if (m.generic !== undefined) {
    let gparts: string[] = [];
    for (let k: usize = 0; k < m.generic.names.length; k++) {
      const name = m.generic.names[k]!;
      const own = m.generic.own[k]!;
      const r = typeof own === "string" ? undefined : typing.rec(own);
      if (r?.kind === "param") {
        if (r.bound !== undefined)
          gparts.push(`${name} extends ${typing.show(r.bound)}`);
        else if (r.within === true && r.concrete !== undefined)
          gparts.push(`${name} extends ${typing.show(r.concrete)}`);
        else if (r.among !== undefined)
          gparts.push(`${name} extends ${typing.show(r.among)}`);
        else gparts.push(name);
      } else {
        gparts.push(`${name} extends ${typing.show(own)}`);
      }
    }
    gen = `<${gparts.join(", ")}>`;
  }
  const opt = m.omittable === true ? "?" : "";
  const thr =
    m.throws !== undefined ? ` throws ${typing.show(m.throws)}` : "";
  return `${opt}${gen}(${parts.join(", ")}) => ${typing.show(m.returns)}${thr}`;
}
