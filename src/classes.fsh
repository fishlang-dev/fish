import assert from "std:assert";
import type { Tables } from "./compilation.fsh";
import { extractContractsWithClass } from "./contracts.fsh";
import { catalogued, CompileError, type Names } from "./diag.fsh";
import type {
  ClassMember,
  ClassNode,
  Expr,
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
  alignMark,
  budgetMark,
  hasConstantTimeMark,
  hasSignalSafeMark,
  hasSoaMark,
  hasNoAllocMark,
  hintsFromMarks,
  markNote,
  soaExpr,
} from "./parser.fsh";
import {
  cloneExpr,
  cloneJsName,
  cloneParam,
  clonePattern,
  cloneStmt,
  cloneStmts,
  cloneTypeNode,
  cloneTypeParam,
  idOfExpr,
  rebuiltParam,
  rebuiltStmts,
  rebuiltTypeNode,
} from "./rebuild.fsh";
import {
  ASYNC_DISPOSE,
  DISPOSE,
  EMBEDDED,
  LIVE,
  MAP_METHODS,
  SET_METHODS,
  type Access,
  type ClassType,
  type JsonAttributes,
  type Type,
  type Typing,
  shortened,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { symbolKey } from "./keys.fsh";
import { STD_BASE } from "./std.fsh";
import type {
  Arenas,
  BodyId,
  ClassId,
  Body,
  ClassInfo,
  FieldDecl,
  Overridden,
  AbstractMember,
} from "./arenas.fsh";
import { deprecation, unstability } from "./docs.fsh";
import { writtenName } from "./defaults.fsh";
import {
  holdsNode,
  holdsPause,
  forEachChild,
  nextId,
  NodeSet,
  reborrowNode,
  renumberParam,
  renumberStmts,
  renumberTypeNode,
  renumberWithIds,
  Rewrites,
  walk,
  walkWhile,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";

// A type parameter bounded by `Lifetime` names a lifetime, which is checked and erased rather
// than instantiated.
export function isLifetime(p: Ref<TypeParam>): boolean {
  return (
    p.constraint !== undefined &&
    p.constraint.kind === "ref" &&
    p.constraint.name === "Lifetime" &&
    p.constraint.args.length === 0
  );
}

// A function or arrow written in a body that is a family of instances, one per call's type
// arguments or comptime values, lifted out of the body around it.
export function instantiated(
  f: Ref<{ typeParams: TypeParam[]; params: Param[] }>,
): boolean {
  return (
    f.typeParams.some((p) => !isLifetime(p)) || f.params.some((p) => p.comptime)
  );
}

// Collects a class declaration's fields and builds the constructor it compiles to. A generic
// class is declared once per set of type arguments, under a name like `Box<i64>`, with
// `scope` saying what its type parameters stand for.
// What declaring one class gathers as it goes through its members. `shared` says a generic
// class's statics were declared by an earlier instance, which every instance shares.
type Declaring = {
  name: string;
  scope: Map<string, Type>;
  type: ClassType;
  shared: boolean;
  fields: FieldDecl[];
  abstracts: AbstractMember[];
  methods: Map<string, BodyId>;
  statics: Map<string, BodyId>;
  staticFields: Map<string, FieldDecl>;
  getters: Map<string, BodyId>;
  setters: Map<string, BodyId>;
};

// What a class's members are named by: its name with long type arguments hashed, since one made
// from a structural type spells out its fields and every member would hold them again. Messages
// show the whole name.
export function memberStem(names: Mut<Names>, name: string): string {
  const short = shortened(name);
  if (short !== name) names.madeUp.set(short, name);
  return short;
}

/** @throws {CompileError} */
export function declareClass(
  tables: Mut<Tables>,
  node: Ref<ClassNode & { name: string }>,
  name: string = node.name,
  scope: Map<string, Type> = new Map<string, Type>(),
): ClassId {
  if (node.decorators.length > 0)
    throw unsupported("unsupported.decorators", {
      start: node.decorators[0]!.start,
      end: node.decorators[0]!.end,
    });
  if (
    node.extends !== undefined &&
    node.extends.kind !== "ident" &&
    !(
      node.extends.kind === "instantiation" &&
      node.extends.expr.kind === "ident"
    )
  ) {
    throw unsupported("unsupported.baseClassExpressions", {
      start: node.extends.start,
      end: node.extends.end,
    });
  }
  const ctor = implementation(node.members);

  const type = tables.typing.classType(
    name,
    scope.size > 0 ? { name: node.name, args: [...scope.values()] } : undefined,
  );
  if (node.abstract) {
    let r = tables.typing.rec(type);
    r.abstract = true;
    tables.typing.setRec(type, r);
  }
  if (node.derives !== undefined && node.derives.includes("C")) {
    let r = tables.typing.rec(type);
    r.c = true;
    tables.typing.setRec(type, r);
  }
  const isCUnion =
    node.derives !== undefined && node.derives.includes("CUnion");
  if (isCUnion) {
    let r = tables.typing.rec(type);
    r.cUnion = true;
    r.c = true;
    tables.typing.setRec(type, r);
  }
  const classAlign = alignMark(node.marks);
  if (classAlign !== undefined) {
    let r = tables.typing.rec(type);
    r.align = classAlign;
    tables.typing.setRec(type, r);
  }
  if (hasSoaMark(node.marks)) {
    const soaAt = soaExpr(node.marks);
    const sStart = soaAt !== undefined ? soaAt.start : node.start;
    const sEnd = soaAt !== undefined ? soaAt.end : node.end;
    let r = tables.typing.rec(type);
    if (r.c === true || r.cUnion === true)
      throw catalogued("E1104", "classes.soaC", [], sStart, sEnd);
    if (node.extends !== undefined)
      throw catalogued("E1104", "classes.soaExtends", [], sStart, sEnd);
    if (node.abstract)
      throw catalogued("E1104", "classes.soaAbstract", [], sStart, sEnd);
    r.soa = true;
    tables.typing.setRec(type, r);
  }
  const json: JsonAttributes[] =
    node.derives !== undefined ? jsonMarks(node.derives) : [];
  if (json.length > 0) {
    let r = tables.typing.rec(type);
    r.json = json;
    tables.typing.setRec(type, r);
  }
  if (node.derives !== undefined && node.derives.includes("JsonStrict")) {
    let r = tables.typing.rec(type);
    r.strict = true;
    tables.typing.setRec(type, r);
  }
  if (node.derives !== undefined && node.derives.includes("Copy")) {
    let r = tables.typing.rec(type);
    r.copy = true;
    tables.typing.setRec(type, r);
  }
  if (node.derives !== undefined && node.derives.includes("Hash")) {
    let r = tables.typing.rec(type);
    r.hash = true;
    tables.typing.setRec(type, r);
  }
  // std's RawJSON, whose text JSON writes as it is; a program's own class of the name isn't it.
  if (
    node.start >= STD_BASE &&
    (node.name === "RawJSON" || node.name === "std RawJSON")
  ) {
    let r = tables.typing.rec(type);
    r.raw = true;
    tables.typing.setRec(type, r);
  }
  // std's Date, which JSON writes as ISO 8601 text and reads back from one; a program's own
  // class of the name isn't it.
  if (node.start >= STD_BASE && node.name === "Date") {
    let r = tables.typing.rec(type);
    r.date = true;
    tables.typing.setRec(type, r);
  }
  // A generic class's statics can't use its type parameters, so every instance shares one set.
  const shared =
    node.typeParams.length > 0 ? tables.genericStatics.get(node) : undefined;
  refuseSelfCapture(node);
  let d: Declaring = {
    name,
    scope: copyScope(scope),
    type,
    shared: shared !== undefined,
    fields: [],
    abstracts: [],
    methods: new Map(),
    statics: shared !== undefined ? shared : new Map(),
    staticFields: new Map(),
    getters: new Map(),
    setters: new Map(),
  };
  let autoBackings = new Map<string, string>();
  for (const m of node.members) {
    if (isCUnion) {
      if (
        m.kind !== "field" ||
        m.modifiers.includes("static") ||
        m.modifiers.includes("accessor") ||
        m.modifiers.includes("abstract")
      )
        throw catalogued("E1007", "classes.cUnionMember", [], m.start, m.end);
      if (m.init !== undefined)
        throw catalogued("E1007", "classes.cUnionInit", [], m.start, m.end);
      if (m.optional || m.definite)
        throw catalogued(
          "E1007",
          "classes.cUnionOptional",
          [],
          m.start,
          m.end,
        );
    }
    if (m.kind === "constructor") continue;
    if ("modifiers" in m && m.modifiers.includes("abstract")) {
      abstractMember(tables, node, d, m);
      continue;
    }
    if (m.kind === "method") {
      method(tables, node, d, m);
      continue;
    }
    if (m.kind === "get" || m.kind === "set") {
      accessor(tables, node, d, m);
      continue;
    }
    if (m.kind === "staticBlock") {
      if (node.typeParams.length > 0)
        throw unsupported("unsupported.staticBlocksInGenericClasses", {
          start: m.start,
          end: m.end,
        });
      continue;
    }
    if (m.kind !== "field")
      throw unsupported(memberForm(m.kind), { start: m.start, end: m.end });
    if (typeof m.name !== "string") throw symbolKey(m.name);
    if (m.modifiers.includes("accessor")) {
      autoAccessor(tables, node, d, m, m.name, autoBackings);
      continue;
    }
    if (m.modifiers.includes("static")) {
      staticField(tables, node, d, m, m.name);
      continue;
    }
    const access = modifiers(
      m.modifiers,
      { start: m.start, end: m.end },
      m.name,
    );
    if (m.definite && m.init !== undefined)
      throw new CompileError(
        "E0703",
        `'${m.name}' has an initializer, so it is assigned already; remove the '!'`,
        m.start,
        m.end,
      );
    if (m.definite && m.type === undefined)
      throw new CompileError(
        "E0104",
        `a field declared with '!' needs its type written, as in '${m.name}!: T'`,
        m.start,
        m.end,
      );
    if (m.type === undefined && m.init === undefined)
      throw catalogued(
        "E0104",
        "resolve.propertyImplicitAny",
        [shownName(m.name)],
        m.start,
        m.end,
      );
    // An optional field is an Option, empty until assigned, and so is a `!` field.
    const init: Expr | undefined =
      m.init !== undefined
        ? cloneExpr(m.init)
        : m.optional || m.definite
          ? { id: nextId(tables.ids), kind: "null", start: m.start, end: m.end }
          : undefined;
    add(
      d,
      fieldOf(
        tables.ids,
        m.name,
        m.type !== undefined ? cloneTypeNode(m.type) : undefined,
        m.optional,
        init,
        access,
        m.modifiers.includes("readonly"),
        { start: m.start, end: m.end },
        m.definite,
        alignMark(m.marks),
      ),
    );
  }
  if (d.methods.has(DISPOSE) && tables.typing.rec(type).c === true)
    throw catalogued(
      "E1007",
      "classes.cStructDispose",
      [],
      node.start,
      node.end,
    );
  if (d.methods.has(DISPOSE) && tables.typing.rec(type).copy === true)
    throw catalogued("E1104", "classes.copyDispose", [], node.start, node.end);
  if (d.methods.has(DISPOSE) && tables.typing.rec(type).soa === true)
    throw catalogued("E1104", "classes.soaDispose", [], node.start, node.end);
  if (d.methods.has(DISPOSE)) {
    let r = tables.typing.rec(type);
    r.disposes = true;
    tables.typing.setRec(type, r);
  }
  const late = [d.methods.get(DISPOSE), d.methods.get(ASYNC_DISPOSE)];
  if (
    late.some(
      (m) => m !== undefined && tables.arenas.bodyOf(m).self?.mutable === true,
    )
  ) {
    let r = tables.typing.rec(type);
    r.changesLate = true;
    tables.typing.setRec(type, r);
  }
  const called = [...d.methods.keys()];
  if (called.length > 0) tables.typing.classMethods.set(type, called);
  const accessors = [...d.getters.keys(), ...d.setters.keys()];
  if (accessors.length > 0) tables.typing.classAccessors.set(type, accessors);
  if (node.typeParams.length > 0 && !d.shared) {
    let statics = new Map<string, BodyId>();
    for (const [n, id] of d.statics) statics.set(n, id);
    tables.genericStatics.setId(node.id, statics);
  }
  let properties: FieldDecl[] = [];
  if (ctor !== undefined) {
    for (const p of ctor.params) {
      if (p.modifiers.length === 0) continue;
      if (p.pattern.kind !== "ident")
        throw unsupported("unsupported.destructuringPatterns", {
          start: p.pattern.start,
          end: p.pattern.end,
        });
      // A defaulted one is lowered to an optional parameter under a hidden name; its field isn't.
      const field = writtenName(tables, p);
      const access = modifiers(
        p.modifiers,
        { start: p.start, end: p.end },
        field,
      );
      // An optional parameter property is an Option, as the parameter is.
      const f = fieldOf(
        tables.ids,
        field,
        p.type !== undefined ? cloneTypeNode(p.type) : undefined,
        p.optional && !tables.defaulted.has(p),
        undefined,
        access,
        p.modifiers.includes("readonly"),
        { start: p.start, end: p.end },
      );
      add(d, cloneFieldDecl(f));
      properties.push(f);
    }
  }
  if (tables.typing.rec(type).soa === true && d.fields.length === 0) {
    const soaAt = soaExpr(node.marks);
    throw catalogued(
      "E1104",
      "classes.soaEmpty",
      [],
      soaAt !== undefined ? soaAt.start : node.start,
      soaAt !== undefined ? soaAt.end : node.end,
    );
  }

  for (const [field, f] of d.staticFields) {
    if (
      d.statics.has(field) ||
      d.statics.has(`get ${field}`) ||
      d.statics.has(`set ${field}`)
    )
      throw catalogued(
        "E0402",
        "expr.duplicateProperty",
        [field],
        f.start,
        f.end,
      );
  }
  for (const key of d.statics.keys()) {
    const found = /^[gs]et (.*)$/.exec(key);
    const accessorName = found !== null ? found[1] : undefined;
    if (accessorName !== undefined && d.statics.has(accessorName)) {
      const m = tables.arenas.bodyOf(d.statics.get(accessorName)!);
      throw catalogued(
        "E0402",
        "expr.duplicateProperty",
        [accessorName],
        m.start,
        m.end,
      );
    }
  }
  for (const member of [
    ...d.methods.keys(),
    ...d.getters.keys(),
    ...d.setters.keys(),
  ]) {
    const clash = d.fields.find((f) => f.name === member);
    if (clash !== undefined)
      throw catalogued(
        "E0402",
        "expr.duplicateProperty",
        [member],
        clash.start,
        clash.end,
      );
    if (
      d.methods.has(member) &&
      (d.getters.has(member) || d.setters.has(member))
    ) {
      const m = tables.arenas.bodyOf(d.methods.get(member)!);
      throw catalogued(
        "E0402",
        "expr.duplicateProperty",
        [member],
        m.start,
        m.end,
      );
    }
  }
  // An abstract accessor's pair must be abstract too, as in TypeScript.
  for (const a of d.abstracts) {
    const pair = tables.arenas.bodyOf(
      a.table === "getters"
        ? d.setters.get(a.name)
        : a.table === "setters"
          ? d.getters.get(a.name)
          : undefined,
    );
    if (pair !== undefined && pair.abstract === undefined)
      throw catalogued(
        "E0701",
        "classes.accessorsBothAbstract",
        [a.name],
        a.start,
        a.end,
      );
  }
  // As in TypeScript, parameter properties are assigned before field initializers run.
  let initializers: Stmt[] = [];
  for (const f of d.fields)
    if (f.init !== undefined)
      initializers.push(assignField(tables.ids, f.name, cloneExpr(f.init), f));
  let prelude: Stmt[] = [];
  for (const f of properties) {
    const value: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name: f.name,
      start: f.start,
      end: f.end,
    };
    prelude.push(assignField(tables.ids, f.name, value, f));
  }
  for (const s of initializers) prelude.push(cloneStmt(s));
  // A class extending nothing binds its parameters' defaults first, since the prelude may read
  // them; a derived one moves its prelude after `super(...)` when it is linked.
  let body: Stmt[] = [];
  let from: usize = 0;
  if (
    node.extends === undefined &&
    ctor !== undefined &&
    ctor.body !== undefined
  ) {
    while (from < ctor.body.length && tables.prologues.has(ctor.body[from]!))
      body.push(cloneStmt(ctor.body[from++]!));
  }
  for (const s of prelude) body.push(cloneStmt(s));
  if (ctor !== undefined && ctor.body !== undefined) {
    for (let i = from; i < ctor.body.length; i++) {
      const cloned = cloneStmt(ctor.body[i]!);
      if (
        autoBackings.size > 0 &&
        cloned.kind === "expr" &&
        cloned.expr.kind === "assign" &&
        cloned.expr.op === "=" &&
        cloned.expr.target.kind === "member" &&
        cloned.expr.target.object.kind === "this" &&
        autoBackings.has(cloned.expr.target.name)
      ) {
        const targetName = cloned.expr.target.name;
        const backing = autoBackings.get(targetName)!;
        autoBackings.delete(targetName);
        body.push({
          ...cloned,
          expr: {
            ...cloned.expr,
            target: { ...cloned.expr.target, name: backing },
          },
        });
        continue;
      }
      body.push(cloned);
    }
  }
  const at =
    ctor !== undefined
      ? { start: ctor.start, end: ctor.end }
      : { start: node.start, end: node.end };
  const rustName = ctor !== undefined ? tables.rust.names.get(ctor) : undefined;
  let ctorParams: Param[] = [];
  if (ctor !== undefined)
    for (const p of ctor.params) ctorParams.push(cloneParam(p));
  let ctorBody = tables.arenas.addBody({
    id: nextId(tables.ids),
    name: `${name}.constructor`,
    scope: copyScope(scope),
    params: ctorParams,
    body,
    returnType: undefined,
    self: { type, constructor: true, mutable: true },
    owner: type,
    start: at.start,
    end: at.end,
  });
  if (rustName !== undefined) {
    ctorBody.foreign = true;
    ctorBody.rust = rustName;
  }
  if (ctor !== undefined && ctor.throws !== undefined)
    ctorBody.throws = cloneTypeNode(ctor.throws);
  if (ctor !== undefined) {
    const budget = budgetMark(ctor.marks);
    if (budget !== undefined) ctorBody.budget = budget;
    if (hasConstantTimeMark(ctor.marks)) ctorBody.constantTime = true;
    if (hasSignalSafeMark(ctor.marks)) ctorBody.signalSafe = true;
    if (hasNoAllocMark(ctor.marks)) ctorBody.noAlloc = true;
    const hints = hintsFromMarks(ctor.marks);
    if (hints !== undefined) ctorBody.hints = hints;
  }
  const ctorContracts = extractContractsWithClass(
    tables.ids,
    ctor !== undefined ? ctor.marks : undefined,
    node.marks,
  );
  if (ctorContracts !== undefined) ctorBody.contracts = ctorContracts;
  for (const m of node.members)
    if (m.kind === "constructor")
      if (m.modifiers.includes("private")) ctorBody.access = "private";
      else if (m.modifiers.includes("protected")) ctorBody.access = "protected";
  // As in TypeScript, `new C()` is a use of a deprecated class as much as of its constructor.
  const deprecated = deprecation(
    node.name,
    ctor !== undefined && ctor.doc !== undefined ? ctor.doc : node.doc,
  );
  if (deprecated !== undefined) ctorBody.deprecated = deprecated;
  const unstable = unstability(
    node.name,
    ctor !== undefined && ctor.doc !== undefined ? ctor.doc : node.doc,
  );
  if (unstable !== undefined) ctorBody.unstable = unstable;
  const constructor = ctorBody.bodyId;
  const required = isCUnion
    ? new Set<string>()
    : new Set(d.fields.map((f) => f.name));
  let overrides: Overridden[] = [];
  for (const m of node.members) {
    const written = plainName(m);
    if (written !== undefined && m.modifiers.includes("override"))
      overrides.push({
        name: written,
        static: m.modifiers.includes("static"),
        start: m.start,
        end: m.end,
      });
  }
  if (ctor !== undefined) {
    for (const p of ctor.params)
      if (p.modifiers.includes("override") && p.pattern.kind === "ident")
        overrides.push({
          name: writtenName(tables, p),
          static: false,
          start: p.start,
          end: p.end,
        });
  }
  const baseName =
    node.extends !== undefined ? extendedName(node.extends) : undefined;
  return tables.arenas.addClass(
    {
      type,
      abstracts: d.abstracts,
      copies: new Map<BodyId, BodyId>(),
      fields: d.fields,
      constructor,
      required,
      initializers: new NodeSet(initializers),
      scope,
      overrides,
      methods: d.methods,
      statics: d.statics,
      staticFields: d.staticFields,
      getters: d.getters,
      setters: d.setters,
      baseName,
      prelude,
      wraps: [],
    },
    node,
  ).classId;
}

// The constructor a class runs: the one written with a body. Bodyless ones before it are its
// overload signatures, which each `new` is checked against.
/** @throws {CompileError} */
function implementation(
  members: Ref<ClassMember[]>,
): Extract<ClassMember, { kind: "constructor" }> | undefined {
  let ctor: Extract<ClassMember, { kind: "constructor" }> | undefined =
    undefined;
  let signature: Span | undefined = undefined;
  for (const m of members) {
    if (m.kind !== "constructor") continue;
    if (m.body !== undefined) {
      if (ctor !== undefined)
        throw catalogued("E0703", "classes.oneConstructor", [], m.start, m.end);
      ctor = { ...m };
      continue;
    }
    if (ctor !== undefined)
      throw catalogued(
        "E0410",
        "overloads.constructorAfter",
        [],
        m.start,
        m.end,
      );
    for (const p of m.params) {
      if (p.default !== undefined)
        throw catalogued(
          "E0410",
          "overloads.noDefault",
          [],
          p.default.start,
          p.default.end,
        );
      if (p.modifiers.length > 0)
        throw catalogued(
          "E0410",
          "overloads.constructorProperty",
          [],
          p.start,
          p.end,
        );
    }
    signature = { start: m.start, end: m.end };
  }
  if (signature !== undefined && ctor === undefined)
    throw catalogued(
      "E0410",
      "overloads.constructorMissing",
      [],
      signature.start,
      signature.end,
    );
  return ctor;
}

// A field as declared, from a field or a parameter property: an optional one is an Option.
// An arrow using `this`, stored in a field of its own object, would leave the object holding a
// borrow of itself, which nothing could drop: refused where it is an instance field's initializer
// or assigned to a field of `this`.
/** @throws {CompileError} */
function refuseSelfCapture(node: Ref<ClassNode>): void {
  for (const m of node.members) {
    if (
      m.kind === "field" &&
      !m.modifiers.includes("static") &&
      m.init !== undefined &&
      capturesThis(m.init!)
    )
      throw selfCapture({ start: m.init!.start, end: m.init!.end });
    if (
      m.kind !== "method" &&
      m.kind !== "constructor" &&
      m.kind !== "get" &&
      m.kind !== "set"
    )
      continue;
    let found: Span | undefined = undefined;
    walk({ of: "classMember", node: m }, (n) => {
      if (found !== undefined || n.of !== "expr") return;
      const e = n.node;
      if (
        e.kind !== "assign" ||
        e.op !== "=" ||
        e.target.kind !== "member" ||
        e.target.object.kind !== "this"
      )
        return;
      if (capturesThis(e.value))
        found = { start: e.value.start, end: e.value.end };
    });
    if (found !== undefined) throw selfCapture(found!);
  }
}

// Whether `e` is an arrow whose body uses `this`; a function expression or class inside it has
// its own.
function capturesThis(e: Ref<Expr>): boolean {
  if (e.kind !== "arrow") return false;
  let uses = false;
  walkWhile({ of: "expr", node: e }, (n) => {
    if (uses) return false;
    if (n.of === "classNode") return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (n.of === "expr" && n.node.kind === "this") uses = true;
    return true;
  });
  return uses;
}

function selfCapture(at: Ref<Span>): CompileError {
  return catalogued("E0210", "classes.arrowFieldThis", [], at.start, at.end);
}

function fieldOf(
  ids: Mut<Ids>,
  name: string,
  written: TypeNode | undefined,
  optional: boolean,
  init: Expr | undefined,
  access: Access,
  readonly: boolean,
  at: Ref<Span>,
  definite: boolean = false,
  align: usize | undefined = undefined,
): FieldDecl {
  const span = { start: at.start, end: at.end };
  const type: TypeNode | undefined =
    written === undefined
      ? undefined
      : optional || definite
        ? {
            id: nextId(ids),
            kind: "union",
            types: [
              cloneTypeNode(written),
              { id: nextId(ids), kind: "ref", name: "null", args: [], ...span },
            ],
            ...span,
          }
        : cloneTypeNode(written);
  let f: FieldDecl = {
    name,
    type,
    init,
    access,
    readonly,
    start: span.start,
    end: span.end,
  };
  if (optional && written !== undefined) f.written = cloneTypeNode(written);
  if (
    !optional &&
    !definite &&
    written !== undefined &&
    spellsUndefined(written)
  )
    f.undefinedSpelled = true;
  if (definite) f.definite = true;
  if (align !== undefined) f.align = align;
  return f;
}

export function cloneFieldDecl(f: Ref<FieldDecl>): FieldDecl {
  let out: FieldDecl = {
    name: f.name,
    type: f.type !== undefined ? cloneTypeNode(f.type) : undefined,
    init: f.init !== undefined ? cloneExpr(f.init) : undefined,
    access: f.access,
    readonly: f.readonly,
    start: f.start,
    end: f.end,
  };
  if (f.written !== undefined) out.written = cloneTypeNode(f.written);
  if (f.undefinedSpelled !== undefined) out.undefinedSpelled = true;
  if (f.definite !== undefined) out.definite = true;
  if (f.align !== undefined) out.align = f.align;
  return out;
}

// A static field can't change, as a top-level `let` can't, so only `static readonly` is one.
/** @throws {CompileError} */
function staticField(
  tables: Mut<Tables>,
  node: Ref<ClassNode>,
  d: Mut<Declaring>,
  m: Ref<Extract<ClassMember, { kind: "field" }>>,
  field: string,
) {
  const at = { start: m.start, end: m.end };
  if (!m.modifiers.includes("readonly"))
    throw catalogued(
      "E0706",
      "classes.staticFieldReadonly",
      [field],
      m.start,
      m.end,
    );
  if (m.definite)
    throw unsupported("unsupported.definiteAssignmentAssertions", at);
  if (node.typeParams.length > 0) classParamIn(node, m, field);
  const blocks = node.members.some((x) => x.kind === "staticBlock");
  if (m.optional && m.init === undefined && m.type === undefined)
    throw catalogued(
      "E0104",
      "resolve.propertyImplicitAny",
      [field],
      m.start,
      m.end,
    );
  if (m.init === undefined && !blocks && !m.optional)
    throw catalogued(
      "E0706",
      "classes.staticReadonlyNeedsValue",
      [shownName(field)],
      m.start,
      m.end,
    );
  if (m.init === undefined && m.type === undefined)
    throw catalogued(
      "E0706",
      "classes.staticBlockFieldType",
      [field],
      m.start,
      m.end,
    );
  const access = modifiers(
    m.modifiers.filter((x) => x !== "static"),
    { start: m.start, end: m.end },
    field,
  );
  if (d.staticFields.has(field))
    throw catalogued(
      "E0402",
      "expr.duplicateProperty",
      [field],
      m.start,
      m.end,
    );
  // An optional field is an Option, empty unless given a value; any other a static block assigns
  // reads its value from what the blocks give.
  const init: Expr =
    m.init !== undefined
      ? cloneExpr(m.init)
      : m.optional
        ? { id: nextId(tables.ids), kind: "null", start: m.start, end: m.end }
        : {
            id: nextId(tables.ids),
            kind: "member",
            object: {
              id: nextId(tables.ids),
              kind: "ident",
              name: staticBlockConst(node.name!),
              start: m.start,
              end: m.end,
            },
            name: field,
            optional: false,
            start: m.start,
            end: m.end,
          };
  const written = m.type !== undefined ? cloneTypeNode(m.type) : undefined;
  const type: TypeNode | undefined =
    written !== undefined && m.optional
      ? {
          id: nextId(tables.ids),
          kind: "union",
          types: [
            written,
            {
              id: nextId(tables.ids),
              kind: "ref",
              name: "null",
              args: [],
              start: m.start,
              end: m.end,
            },
          ],
          start: m.start,
          end: m.end,
        }
      : written;
  d.staticFields.set(field, {
    name: field,
    type,
    init,
    access,
    readonly: true,
    start: m.start,
    end: m.end,
  });
}

// TypeScript's rules: only an abstract class has abstract members, which are fields, or methods
// or accessors without a body, never private or static.
/** @throws {CompileError} */
function abstractMember(
  tables: Mut<Tables>,
  node: Ref<ClassNode>,
  d: Mut<Declaring>,
  m: Ref<ClassMember>,
) {
  const at = { start: m.start, end: m.end };
  if (!node.abstract)
    throw catalogued(
      "E0701",
      "classes.abstractOutsideAbstractClass",
      [],
      m.start,
      m.end,
    );
  if (m.kind === "field") {
    abstractField(tables, node, d, m);
    return;
  }
  if (m.kind !== "method" && m.kind !== "get" && m.kind !== "set")
    throw unsupported(
      m.kind === "index" || m.kind === "staticBlock"
        ? memberForm(m.kind)
        : "unsupported.abstractMembers",
      at,
    );
  const name = spelledName(m);
  if (m.modifiers.includes("static"))
    throw catalogued("E0701", "classes.staticAbstract", [], m.start, m.end);
  if (m.modifiers.includes("private") || name.startsWith("#"))
    throw catalogued("E0701", "classes.abstractPrivate", [], m.start, m.end);
  if (hasBody(m))
    throw catalogued("E0701", "classes.abstractBody", [name], m.start, m.end);
  if (m.kind === "method" && m.optional)
    throw unsupported("unsupported.optionalMethods", at);
  if (m.kind !== "set" && m.returnType === undefined)
    throw catalogued(
      "E0701",
      "classes.abstractReturnType",
      [name],
      m.start,
      m.end,
    );
  const access = modifiers(
    m.modifiers.filter((x) => x !== "abstract" && x !== "async"),
    { start: m.start, end: m.end },
    name,
  );
  const table: Table =
    m.kind === "method" ? "methods" : m.kind === "get" ? "getters" : "setters";
  const kept = m.modifiers.filter((x) => x !== "abstract");
  const made =
    m.kind === "method"
      ? method(tables, node, d, { ...m, modifiers: kept, body: [] })
      : accessor(tables, node, d, { ...m, modifiers: kept, body: [] });
  if (made !== undefined) {
    let signature = tables.arenas.bodyMut(made);
    signature.abstract = true;
  }
  d.abstracts.push({ name, table, access, start: m.start, end: m.end });
}

// An abstract field has no storage of its own: it is an abstract getter, and unless it is
// `readonly` an abstract setter, which each concrete class supplies with a field or accessors.
/** @throws {CompileError} */
function abstractField(
  tables: Mut<Tables>,
  node: Ref<ClassNode>,
  d: Mut<Declaring>,
  m: Ref<Extract<ClassMember, { kind: "field" }>>,
) {
  if (typeof m.name !== "string") throw symbolKey(m.name);
  const name = m.name;
  if (m.modifiers.includes("static"))
    throw catalogued("E0701", "classes.staticAbstract", [], m.start, m.end);
  if (m.modifiers.includes("private") || name.startsWith("#"))
    throw catalogued("E0701", "classes.abstractPrivate", [], m.start, m.end);
  if (m.init !== undefined)
    throw catalogued(
      "E0701",
      "classes.abstractInitializer",
      [name],
      m.start,
      m.end,
    );
  if (m.optional)
    throw unsupported("unsupported.optionalAbstractFields", {
      start: m.start,
      end: m.end,
    });
  if (m.type === undefined)
    throw catalogued(
      "E0701",
      "classes.abstractFieldType",
      [name],
      m.start,
      m.end,
    );
  const type: Ref<TypeNode> = m.type;
  const kept: Modifier[] = m.modifiers.filter(
    (x) => x !== "abstract" && x !== "readonly" && x !== "accessor",
  );
  const access = modifiers(kept, { start: m.start, end: m.end }, name);
  const get: Extract<ClassMember, { kind: "get" | "set" }> = {
    id: m.id,
    kind: "get",
    name,
    params: [],
    returnType: cloneTypeNode(type),
    body: [],
    modifiers: kept.clone(),
    decorators: [],
    start: m.start,
    end: m.end,
  };
  const getterId = accessor(tables, node, d, get);
  let getter = tables.arenas.bodyMut(getterId);
  getter.abstract = true;
  d.abstracts.push({
    name,
    table: "getters",
    access,
    field: true,
    start: m.start,
    end: m.end,
  });
  if (m.modifiers.includes("readonly")) return;
  const pattern: Pattern = {
    id: nextId(tables.ids),
    kind: "ident",
    name: "value",
    start: m.start,
    end: m.end,
  };
  const param: Param = {
    id: nextId(tables.ids),
    pattern,
    type: cloneTypeNode(type),
    optional: false,
    rest: false,
    default: undefined,
    modifiers: [],
    decorators: [],
    comptime: false,
    start: m.start,
    end: m.end,
  };
  const set: Extract<ClassMember, { kind: "get" | "set" }> = {
    id: nextId(tables.ids),
    kind: "set",
    name,
    params: [param],
    returnType: undefined,
    body: [],
    modifiers: kept,
    decorators: [],
    start: m.start,
    end: m.end,
  };
  const setterId = accessor(tables, node, d, set);
  let setter = tables.arenas.bodyMut(setterId);
  setter.abstract = true;
  d.abstracts.push({
    name,
    table: "setters",
    access,
    field: true,
    start: m.start,
    end: m.end,
  });
}

// An auto-accessor (`accessor x = 1`) lowers to a private backing field plus a getter and
// (unless `readonly`) a setter. A static auto-accessor uses a `static readonly` Lock backing
// field so it can be mutated safely, or a plain `static readonly` field when `readonly`.
/** @throws {CompileError} */
function autoAccessor(
  tables: Mut<Tables>,
  node: Ref<ClassNode & { name: string }>,
  d: Mut<Declaring>,
  m: Ref<Extract<ClassMember, { kind: "field" }>>,
  name: string,
  autoBackings: Mut<Map<string, string>>,
): void {
  const at = { start: m.start, end: m.end };
  const isStatic = m.modifiers.includes("static");
  const isReadonly = m.modifiers.includes("readonly");
  const kept = m.modifiers.filter((x) => x !== "accessor" && x !== "readonly");
  // Validate modifiers (accessibility, override, etc.) up front.
  modifiers(
    kept.filter((x) => x !== "static"),
    { start: m.start, end: m.end },
    name,
  );
  const backing = `#__accessor_${name}@${node.name}`;
  const span = { start: m.start, end: m.end };

  const valueType: TypeNode | undefined =
    m.type === undefined
      ? undefined
      : m.optional
        ? {
            id: nextId(tables.ids),
            kind: "union",
            types: [
              cloneTypeNode(m.type),
              {
                id: nextId(tables.ids),
                kind: "ref",
                name: "null",
                args: [],
                ...span,
              },
            ],
            ...span,
          }
        : cloneTypeNode(m.type);

  if (isStatic) {
    if (m.definite)
      throw unsupported("unsupported.definiteAssignmentAssertions", at);
    if (node.typeParams.length > 0) classParamIn(node, m, name);
    if (m.optional && m.init === undefined && m.type === undefined)
      throw catalogued(
        "E0104",
        "resolve.propertyImplicitAny",
        [shownName(name)],
        m.start,
        m.end,
      );
    if (m.init === undefined && !m.optional)
      throw catalogued(
        "E0706",
        "classes.staticReadonlyNeedsValue",
        [shownName(name)],
        m.start,
        m.end,
      );
    const rawInit: Expr =
      m.init !== undefined
        ? cloneExpr(m.init)
        : { id: nextId(tables.ids), kind: "null", ...span };
    const lockTypeArgs: TypeNode[] =
      valueType !== undefined ? [cloneTypeNode(valueType)] : [];
    const lockCallee: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name: "Lock",
      ...span,
    };
    const backingInit: Expr = isReadonly
      ? rawInit
      : {
          id: nextId(tables.ids),
          kind: "new",
          callee: lockCallee,
          typeArgs: lockTypeArgs,
          args: [rawInit],
          ...span,
        };
    const backingType: TypeNode | undefined = isReadonly
      ? valueType !== undefined
        ? cloneTypeNode(valueType)
        : undefined
      : valueType !== undefined
        ? {
            id: nextId(tables.ids),
            kind: "ref",
            name: "Lock",
            args: [cloneTypeNode(valueType)],
            ...span,
          }
        : undefined;
    d.staticFields.set(backing, {
      name: backing,
      type: backingType,
      init: backingInit,
      access: "private",
      readonly: true,
      start: m.start,
      end: m.end,
    });
    const backingRef: Expr = {
      id: nextId(tables.ids),
      kind: "member",
      object: {
        id: nextId(tables.ids),
        kind: "ident",
        name: node.name,
        ...span,
      },
      name: backing,
      optional: false,
      ...span,
    };
    const getExpr: Expr = isReadonly
      ? {
          id: nextId(tables.ids),
          kind: "call",
          callee: {
            id: nextId(tables.ids),
            kind: "member",
            object: backingRef,
            name: "clone",
            optional: false,
            ...span,
          },
          typeArgs: [],
          args: [],
          optional: false,
          ...span,
        }
      : {
          id: nextId(tables.ids),
          kind: "call",
          callee: {
            id: nextId(tables.ids),
            kind: "member",
            object: backingRef,
            name: "update",
            optional: false,
            ...span,
          },
          typeArgs: [],
          args: [
            {
              id: nextId(tables.ids),
              kind: "arrow",
              move: false,
              async: false,
              typeParams: [],
              params: [
                {
                  id: nextId(tables.ids),
                  pattern: {
                    id: nextId(tables.ids),
                    kind: "ident",
                    name: "v",
                    ...span,
                  },
                  type: undefined,
                  optional: false,
                  rest: false,
                  default: undefined,
                  modifiers: [],
                  decorators: [],
                  comptime: false,
                  ...span,
                },
              ],
              returnType: undefined,
              body: {
                id: nextId(tables.ids),
                kind: "call",
                callee: {
                  id: nextId(tables.ids),
                  kind: "member",
                  object: {
                    id: nextId(tables.ids),
                    kind: "ident",
                    name: "v",
                    ...span,
                  },
                  name: "clone",
                  optional: false,
                  ...span,
                },
                typeArgs: [],
                args: [],
                optional: false,
                ...span,
              },
              ...span,
            },
          ],
          optional: false,
          ...span,
        };
    const getMember: Extract<ClassMember, { kind: "get" | "set" }> = {
      id: nextId(tables.ids),
      kind: "get",
      name,
      params: [],
      returnType:
        valueType !== undefined ? cloneTypeNode(valueType) : undefined,
      body: [
        {
          id: nextId(tables.ids),
          kind: "return",
          value: getExpr,
          ...span,
        },
      ],
      modifiers: kept.clone(),
      decorators: [],
      doc: m.doc,
      ...span,
    };
    accessor(tables, node, d, getMember);
    if (isReadonly) return;
    const setParam: Param = {
      id: nextId(tables.ids),
      pattern: {
        id: nextId(tables.ids),
        kind: "ident",
        name: "value",
        ...span,
      },
      type: valueType !== undefined ? cloneTypeNode(valueType) : undefined,
      optional: false,
      rest: false,
      default: undefined,
      modifiers: [],
      decorators: [],
      comptime: false,
      ...span,
    };
    const setMember: Extract<ClassMember, { kind: "get" | "set" }> = {
      id: nextId(tables.ids),
      kind: "set",
      name,
      params: [setParam],
      returnType: undefined,
      body: [
        {
          id: nextId(tables.ids),
          kind: "expr",
          expr: {
            id: nextId(tables.ids),
            kind: "call",
            callee: {
              id: nextId(tables.ids),
              kind: "member",
              object: {
                id: nextId(tables.ids),
                kind: "member",
                object: {
                  id: nextId(tables.ids),
                  kind: "ident",
                  name: node.name,
                  ...span,
                },
                name: backing,
                optional: false,
                ...span,
              },
              name: "update",
              optional: false,
              ...span,
            },
            typeArgs: [],
            args: [
              {
                id: nextId(tables.ids),
                kind: "arrow",
                move: false,
                async: false,
                typeParams: [],
                params: [
                  {
                    id: nextId(tables.ids),
                    pattern: {
                      id: nextId(tables.ids),
                      kind: "ident",
                      name: "v",
                      ...span,
                    },
                    type: undefined,
                    optional: false,
                    rest: false,
                    default: undefined,
                    modifiers: [],
                    decorators: [],
                    comptime: false,
                    ...span,
                  },
                ],
                returnType: undefined,
                body: [
                  {
                    id: nextId(tables.ids),
                    kind: "expr",
                    expr: {
                      id: nextId(tables.ids),
                      kind: "assign",
                      op: "=",
                      target: {
                        id: nextId(tables.ids),
                        kind: "ident",
                        name: "v",
                        ...span,
                      },
                      value: {
                        id: nextId(tables.ids),
                        kind: "ident",
                        name: "value",
                        ...span,
                      },
                      ...span,
                    },
                    ...span,
                  },
                ],
                ...span,
              },
            ],
            optional: false,
            ...span,
          },
          ...span,
        },
      ],
      modifiers: kept,
      decorators: [],
      doc: m.doc,
      ...span,
    };
    const setterId = accessor(tables, node, d, setMember);
    if (valueType === undefined) {
      let body = tables.arenas.bodyMut(setterId);
      body.backingField = backing;
    }
    return;
  }

  // Instance auto-accessor.
  if (m.definite && m.init !== undefined)
    throw new CompileError(
      "E0703",
      `'${shownName(name)}' has an initializer, so it is assigned already; remove the '!'`,
      m.start,
      m.end,
    );
  if (m.definite && m.type === undefined)
    throw new CompileError(
      "E0104",
      `a field declared with '!' needs its type written, as in '${shownName(name)}!: T'`,
      m.start,
      m.end,
    );
  if (m.type === undefined && m.init === undefined)
    throw catalogued(
      "E0104",
      "resolve.propertyImplicitAny",
      [shownName(name)],
      m.start,
      m.end,
    );
  const init: Expr | undefined =
    m.init !== undefined
      ? cloneExpr(m.init)
      : m.optional || m.definite
        ? { id: nextId(tables.ids), kind: "null", ...span }
        : undefined;
  if (init === undefined) autoBackings.set(name, backing);
  add(
    d,
    fieldOf(
      tables.ids,
      backing,
      m.type !== undefined ? cloneTypeNode(m.type) : undefined,
      m.optional,
      init,
      "private",
      isReadonly,
      at,
      m.definite,
    ),
  );

  const getMember: Extract<ClassMember, { kind: "get" | "set" }> = {
    id: nextId(tables.ids),
    kind: "get",
    name,
    params: [],
    returnType: valueType !== undefined ? cloneTypeNode(valueType) : undefined,
    body: [
      {
        id: nextId(tables.ids),
        kind: "return",
        value: {
          id: nextId(tables.ids),
          kind: "call",
          callee: {
            id: nextId(tables.ids),
            kind: "member",
            object: {
              id: nextId(tables.ids),
              kind: "member",
              object: { id: nextId(tables.ids), kind: "this", ...span },
              name: backing,
              optional: false,
              ...span,
            },
            name: "clone",
            optional: false,
            ...span,
          },
          typeArgs: [],
          args: [],
          optional: false,
          ...span,
        },
        ...span,
      },
    ],
    modifiers: kept.clone(),
    decorators: [],
    doc: m.doc,
    ...span,
  };
  accessor(tables, node, d, getMember);
  if (isReadonly) return;

  const setParam: Param = {
    id: nextId(tables.ids),
    pattern: {
      id: nextId(tables.ids),
      kind: "ident",
      name: "value",
      ...span,
    },
    type: valueType !== undefined ? cloneTypeNode(valueType) : undefined,
    optional: false,
    rest: false,
    default: undefined,
    modifiers: [],
    decorators: [],
    comptime: false,
    ...span,
  };
  const setMember: Extract<ClassMember, { kind: "get" | "set" }> = {
    id: nextId(tables.ids),
    kind: "set",
    name,
    params: [setParam],
    returnType: undefined,
    body: [
      {
        id: nextId(tables.ids),
        kind: "expr",
        expr: {
          id: nextId(tables.ids),
          kind: "assign",
          op: "=",
          target: {
            id: nextId(tables.ids),
            kind: "member",
            object: { id: nextId(tables.ids), kind: "this", ...span },
            name: backing,
            optional: false,
            ...span,
          },
          value: {
            id: nextId(tables.ids),
            kind: "ident",
            name: "value",
            ...span,
          },
          ...span,
        },
        ...span,
      },
    ],
    modifiers: kept,
    decorators: [],
    doc: m.doc,
    ...span,
  };
  const setterId = accessor(tables, node, d, setMember);
  if (valueType === undefined) {
    let body = tables.arenas.bodyMut(setterId);
    body.backingField = backing;
  }
}

// A member's statements for its body, or none when those of a generic class's member are already
// kept for another of its instances.
function memberStatements(
  arenas: Ref<Arenas>,
  member: usize,
  body: Ref<Stmt[]>,
): Stmt[] {
  if (arenas.holdsMember(member)) return [];
  return cloneStmts(body);
}

/** @throws {CompileError} */
function accessor(
  tables: Mut<Tables>,
  node: Ref<ClassNode>,
  d: Mut<Declaring>,
  m: Ref<Extract<ClassMember, { kind: "get" | "set" }>>,
): BodyId {
  const isStatic = m.modifiers.includes("static");
  const at = { start: m.start, end: m.end };
  if (typeof m.name !== "string") throw symbolKey(m.name);
  const name = m.name;
  // A generic class's instances share its static accessors, as they do its static methods.
  if (isStatic && d.shared) return d.statics.get(`${m.kind} ${name}`)!;
  const generic = isStatic && node.typeParams.length > 0;
  if (generic) classParamIn(node, m, name);
  const access = modifiers(
    m.modifiers.filter((x) => x !== "static"),
    { start: m.start, end: m.end },
    name,
  );
  if (name === "constructor")
    throw catalogued(
      "E0705",
      "classes.accessorConstructor",
      [],
      m.start,
      m.end,
    );
  if (m.body === undefined)
    throw unsupported("unsupported.accessorsWithoutBody", at);
  const key = isStatic ? `${m.kind} ${name}` : name;
  const taken = isStatic
    ? d.statics.has(key)
    : m.kind === "get"
      ? d.getters.has(key)
      : d.setters.has(key);
  if (taken)
    throw catalogued(
      "E0705",
      m.kind === "get" ? "classes.duplicateGetter" : "classes.duplicateSetter",
      [shownName(name)],
      m.start,
      m.end,
    );
  if (m.kind === "set" && m.params.length !== 1)
    throw catalogued("E0705", "classes.setterOneParam", [], m.start, m.end);
  if (m.kind === "set" && m.returnType !== undefined)
    throw catalogued(
      "E0705",
      "classes.setterReturnType",
      [],
      m.returnType.start,
      m.returnType.end,
    );
  const first = firstParam(m.params);
  if (
    isStatic &&
    first !== undefined &&
    first.pattern.kind === "ident" &&
    first.pattern.name === "this"
  )
    throw catalogued(
      "E0706",
      "classes.staticAccessorThis",
      [],
      first.start,
      first.end,
    );
  const stem = memberStem(tables.names, d.name);
  const made = tables.arenas.addBody(
    {
      id: nextId(tables.ids),
      // A generic class's static accessor belongs to the class, not to the instance declaring it first.
      name: `${generic ? node.name! : stem}.${isStatic ? "static " : ""}${m.kind} ${name}`,
      scope: generic ? new Map<string, Type>() : copyScope(d.scope),
      params: m.params.map((p) => cloneParam(p)),
      body: memberStatements(tables.arenas, m.id, m.body),
      returnType:
        m.returnType !== undefined ? cloneTypeNode(m.returnType) : undefined,
      accessor: true,
      owner: d.type,
      access,
      start: m.start,
      end: m.end,
    },
    node.typeParams.length > 0 ? m.id : undefined,
  ).bodyId;
  let added = tables.arenas.bodyMut(made);
  if (!isStatic)
    added.self = {
      type: d.type,
      constructor: false,
      mutable: m.kind === "set",
    };
  if (m.throws !== undefined) added.throws = cloneTypeNode(m.throws);
  const deprecated = deprecation(`${node.name ?? d.name}.${name}`, m.doc);
  if (deprecated !== undefined) added.deprecated = deprecated;
  const budget = budgetMark(m.marks);
  if (budget !== undefined) added.budget = budget;
  if (hasConstantTimeMark(m.marks)) added.constantTime = true;
  if (hasSignalSafeMark(m.marks)) added.signalSafe = true;
  if (hasNoAllocMark(m.marks)) added.noAlloc = true;
  const accContracts = extractContractsWithClass(
    tables.ids,
    m.marks,
    !isStatic ? node.marks : undefined,
  );
  if (accContracts !== undefined) added.contracts = accContracts;
  const hints = hintsFromMarks(m.marks);
  if (hints !== undefined) added.hints = hints;
  const unstable = unstability(`${node.name ?? d.name}.${name}`, m.doc);
  if (unstable !== undefined) added.unstable = unstable;
  if (isStatic) d.statics.set(key, made);
  else if (m.kind === "get") d.getters.set(key, made);
  else d.setters.set(key, made);
  return made;
}

/** @throws {CompileError} */
function method(
  tables: Mut<Tables>,
  node: Ref<ClassNode & { name?: string }>,
  d: Mut<Declaring>,
  m: Ref<Extract<ClassMember, { kind: "method" }>>,
): BodyId | undefined {
  const isStatic = m.modifiers.includes("static");
  if (isStatic && d.shared) return undefined;
  if (typeof m.name !== "string") throw symbolKey(m.name);
  const name = m.name;
  const access = modifiers(
    m.modifiers.filter((x) => x !== "static" && x !== "async"),
    { start: m.start, end: m.end },
    name,
  );
  if (m.optional)
    throw unsupported("unsupported.optionalMethods", {
      start: m.start,
      end: m.end,
    });
  if (m.body === undefined)
    throw catalogued(
      "E0410",
      "classes.noImplementation",
      [shownName(name)],
      m.start,
      m.end,
    );
  if (name === "constructor")
    throw catalogued("E0407", "classes.methodConstructor", [], m.start, m.end);
  if (isStatic ? d.statics.has(name) : d.methods.has(name))
    throw catalogued(
      "E0402",
      "classes.duplicateMethod",
      [shownName(name)],
      m.start,
      m.end,
    );
  const first = firstParam(m.params);
  const receiver =
    first !== undefined &&
    first.pattern.kind === "ident" &&
    first.pattern.name === "this"
      ? first
      : undefined;
  if (receiver !== undefined && isStatic)
    throw catalogued(
      "E0706",
      "resolve.staticNoThis",
      [],
      receiver.start,
      receiver.end,
    );
  const rustName = tables.rust.names.get(m);
  if (name === DISPOSE || name === ASYNC_DISPOSE)
    disposerShape(m, receiver, rustName !== undefined, name === ASYNC_DISPOSE);
  let params: Param[] = [];
  for (let i: usize = receiver !== undefined ? 1 : 0; i < m.params.length; i++)
    params.push(cloneParam(m.params[i]!));
  if (!isStatic) {
    // Each instance renames its own copy, leaving the written parameters as they are.
    let rewrites = new Rewrites();
    for (const p of params)
      if (p.type !== undefined) namesClass(tables.ids, rewrites, node, p);
    let rebuilt: Param[] = [];
    while (params.length > 0)
      rebuilt.push(rebuiltParam(params.shift()!, rewrites));
    params = rebuilt;
  }
  if (isStatic) classParamIn(node, m, name);
  // A disposer gives nothing, written or not, so its body can't return a value a drop would lose.
  const nothing: TypeNode | undefined =
    name === DISPOSE
      ? {
          id: nextId(tables.ids),
          kind: "ref",
          name: "void",
          args: [],
          start: m.start,
          end: m.end,
        }
      : name === ASYNC_DISPOSE
        ? {
            id: nextId(tables.ids),
            kind: "ref",
            name: "Promise",
            args: [
              {
                id: nextId(tables.ids),
                kind: "ref",
                name: "void",
                args: [],
                start: m.start,
                end: m.end,
              },
            ],
            start: m.start,
            end: m.end,
          }
        : undefined;
  const selfRefAt =
    receiver !== undefined &&
    receiver.type !== undefined &&
    receiver.type.kind === "ref" &&
    receiver.type.name === "Ref"
      ? receiver.type.start
      : undefined;
  let selfInfo: Body["self"] = isStatic
    ? undefined
    : {
        type: d.type,
        constructor: false,
        mutable: receiver !== undefined ? mutates(receiver) : false,
        owned: receiver !== undefined ? owns(receiver) : false,
        interior: receiver !== undefined ? changesWithin(receiver) : false,
      };
  if (selfInfo !== undefined && receiver !== undefined) {
    selfInfo.explicit = true;
    if (selfRefAt !== undefined) selfInfo.refAt = selfRefAt;
  }
  const stem = memberStem(tables.names, d.name);
  const body = tables.arenas.addBody(
    {
      id: nextId(tables.ids),
      // A static method has its own symbol, since an instance method may share its name.
      name: `${isStatic ? node.name! : stem}.${isStatic ? "static " : ""}${name}`,
      scope: isStatic ? new Map<string, Type>() : copyScope(d.scope),
      params,
      body: memberStatements(tables.arenas, m.id, m.body),
      returnType:
        m.returnType !== undefined ? cloneTypeNode(m.returnType) : nothing,
      typeParams: m.typeParams.map((p) => cloneTypeParam(p)),
      self: selfInfo,
      owner: d.type,
      access,
      start: m.start,
      end: m.end,
    },
    node.typeParams.length > 0 ? m.id : undefined,
  );
  if (m.throws !== undefined) body.throws = cloneTypeNode(m.throws);
  const deprecated = deprecation(`${node.name ?? d.name}.${name}`, m.doc);
  if (deprecated !== undefined) body.deprecated = deprecated;
  const mustUse = markNote(m.marks, "mustUse");
  if (mustUse !== undefined) body.mustUse = mustUse;
  const budget = budgetMark(m.marks);
  if (budget !== undefined) body.budget = budget;
  if (hasConstantTimeMark(m.marks)) body.constantTime = true;
  if (hasSignalSafeMark(m.marks)) body.signalSafe = true;
  if (hasNoAllocMark(m.marks)) body.noAlloc = true;
  const methodContracts = extractContractsWithClass(
    tables.ids,
    m.marks,
    !isStatic ? node.marks : undefined,
  );
  if (methodContracts !== undefined) body.contracts = methodContracts;
  const hints = hintsFromMarks(m.marks);
  if (hints !== undefined) body.hints = hints;
  const unstable = unstability(`${node.name ?? d.name}.${name}`, m.doc);
  if (unstable !== undefined) body.unstable = unstable;
  if (m.modifiers.includes("async")) body.async = true;
  if (m.generator) body.generator = true;
  if (rustName !== undefined) {
    body.foreign = true;
    body.rust = rustName;
  }
  if (m.signature !== undefined) body.signature = true;
  const made = body.bodyId;
  // The implementation comes right after its signatures.
  if (m.overloadNames !== undefined) {
    let overloads: BodyId[] = [];
    for (const w of m.overloadNames)
      overloads.push(isStatic ? d.statics.get(w)! : d.methods.get(w)!);
    body.overloads = overloads;
  }
  if (isStatic) d.statics.set(name, made);
  else d.methods.set(name, made);
  return made;
}

const isVoid = (t: Ref<TypeNode>): boolean =>
  t.kind === "ref" && t.name === "void" && t.args.length === 0;

// A disposer runs when its instance is dropped: nothing calls it, so it takes nothing but the
// instance it borrows, gives nothing, and has nowhere to send an error. An async one, `awaited`,
// is awaited where an `await using` declaration's scope ends, which is where its error goes.
/** @throws {CompileError} */
function disposerShape(
  m: Ref<Extract<ClassMember, { kind: "method" }>>,
  receiver: Ref<Param> | undefined,
  foreign: boolean,
  awaited: boolean,
): void {
  const extra = m.params.length > (receiver !== undefined ? 1 : 0);
  const promised =
    m.returnType !== undefined &&
    m.returnType.kind === "ref" &&
    m.returnType.name === "Promise" &&
    m.returnType.args.length === 1 &&
    isVoid(m.returnType.args[0]!);
  const gives =
    m.returnType !== undefined && !(awaited ? promised : isVoid(m.returnType));
  // The key of the message saying what is wrong with it.
  let wrong: string | undefined = undefined;
  let at: Span = { start: m.start, end: m.end };
  if (m.modifiers.includes("static")) wrong = "classes.disposerStatic";
  else if (!awaited && m.modifiers.includes("async"))
    wrong = "classes.disposerAsync";
  else if (awaited && !m.modifiers.includes("async"))
    wrong = "classes.disposerNotAsync";
  else if (m.generator) wrong = "classes.disposerGenerator";
  else if (foreign)
    wrong = awaited ? "classes.disposerRust" : "classes.disposerRustDrop";
  else if (m.typeParams.length > 0) wrong = "classes.disposerTypeParams";
  else if (extra) {
    wrong = "classes.disposerParams";
    const last = m.params.length - 1;
    at = { start: m.params[last]!.start, end: m.params[last]!.end };
  } else if (!awaited && m.throws !== undefined) {
    wrong = "classes.disposerThrows";
    at = { start: m.throws.start, end: m.throws.end };
  } else if (receiver !== undefined && owns(receiver)) {
    wrong = awaited ? "classes.disposerOwnsHeld" : "classes.disposerOwns";
    at = { start: receiver.start, end: receiver.end };
  } else if (gives) {
    wrong = awaited
      ? "classes.disposerReturnsPromise"
      : "classes.disposerReturnsNothing";
    at = { start: m.returnType!.start, end: m.returnType!.end };
  }
  if (wrong === undefined) return;
  const shape = awaited
    ? "'async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { ... }'"
    : "'[Symbol.dispose](this: Mut<this>): void { ... }'";
  throw catalogued(
    "E0710",
    wrong,
    [awaited ? ASYNC_DISPOSE : DISPOSE, shape],
    at.start,
    at.end,
  );
}

// As in TypeScript, a static member can't name the class's type parameters, only its own.
/** @throws {CompileError} */
function classParamIn(node: Ref<ClassNode>, m: Ref<ClassMember>, name: string) {
  let outer = new Set<string>();
  for (const p of node.typeParams) outer.add(p.name);
  const used = classParamUse(
    { of: "classMember", node: m },
    outer,
    new Set<string>(),
  );
  if (used === undefined) return;
  if (m.kind !== "method")
    throw catalogued(
      "E0706",
      "classes.staticMemberTypeParam",
      [used.name, shownName(name)],
      used.start,
      used.end,
    );
  throw catalogued(
    "E0706",
    "classes.staticMethodTypeParam",
    [used.name, shownName(name)],
    used.start,
    used.end,
  );
}

// Where a node names one of `outer` that isn't `hidden`. A function inside declaring its own type
// parameter of that name hides the class's.
function classParamUse(
  n: AnyNode,
  outer: Ref<Set<string>>,
  hidden: Ref<Set<string>>,
): { name: string; start: usize; end: usize } | undefined {
  if (
    n.of === "typeNode" &&
    n.node.kind === "ref" &&
    n.node.args.length === 0 &&
    outer.has(n.node.name) &&
    !hidden.has(n.node.name)
  )
    return { name: n.node.name, start: n.node.start, end: n.node.end };
  let inner = new Set<string>([...hidden]);
  for (const name of typeParamNames(reborrowNode(n))) inner.add(name);
  let hit: { name: string; start: usize; end: usize } | undefined = undefined;
  forEachChild(n, (c) => {
    if (hit === undefined) hit = classParamUse(c, outer, inner);
  });
  return hit;
}

// The type parameters a node declares.
function typeParamNames(n: AnyNode): string[] {
  if (
    n.of === "stmt" &&
    (n.node.kind === "function" ||
      n.node.kind === "class" ||
      n.node.kind === "typeAlias" ||
      n.node.kind === "interface")
  )
    return n.node.typeParams.map((p) => p.name);
  if (
    n.of === "expr" &&
    (n.node.kind === "arrow" ||
      n.node.kind === "function" ||
      n.node.kind === "class")
  )
    return n.node.typeParams.map((p) => p.name);
  if (n.of === "classMember" && n.node.kind === "method")
    return n.node.typeParams.map((p) => p.name);
  if (n.of === "objectProp" && n.node.kind === "method")
    return n.node.typeParams.map((p) => p.name);
  if (n.of === "typeNode" && n.node.kind === "function")
    return n.node.typeParams.map((p) => p.name);
  if (
    n.of === "typeMember" &&
    (n.node.kind === "method" ||
      n.node.kind === "call" ||
      n.node.kind === "construct")
  )
    return n.node.typeParams.map((p) => p.name);
  if (n.of === "func") return n.node.typeParams.map((p) => p.name);
  if (n.of === "typeAlias") return n.node.typeParams.map((p) => p.name);
  if (n.of === "interface") return n.node.typeParams.map((p) => p.name);
  if (n.of === "classNode") return n.node.typeParams.map((p) => p.name);
  return [];
}

// In a parameter's type, `this` names the class, as in `equals(other: Ref<this>)`.
function namesClass(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  node: Ref<ClassNode & { name?: string }>,
  p: Ref<Param>,
): void {
  if (p.type === undefined) return;
  walkWhile({ of: "typeNode", node: p.type }, (n) => {
    if (
      n.of !== "typeNode" ||
      n.node.kind !== "ref" ||
      n.node.name !== "this" ||
      n.node.args.length !== 0
    )
      return true;
    const t = n.node;
    const args = node.typeParams.map((q): TypeNode => ({
      id: nextId(ids),
      kind: "ref",
      name: q.name,
      args: [],
      start: q.start,
      end: q.end,
    }));
    rewrites.replaceTypeNode(t, { ...t, name: node.name!, args });
    return false;
  });
}

/** @throws {CompileError} */
function add(d: Mut<Declaring>, f: FieldDecl): void {
  if (d.fields.some((other) => other.name === f.name))
    throw catalogued(
      "E0402",
      "expr.duplicateProperty",
      [shownName(f.name)],
      f.start,
      f.end,
    );
  d.fields.push(f);
}

// A `#name` belongs to the class whose body declares it, so a subclass declaring a `#name` its
// base also declares gets a separate member: inside its body the name is renamed `#name@Class`,
// and the base's code, its copies included, keeps reaching the base's own.
export function separatePrivateNames(program: Mut<Stmt[]>): void {
  let bases = new Map<string, string>();
  let declared = new Map<string, string[]>();
  for (const s of program) {
    if (s.kind !== "class" || s.name === undefined) continue;
    const base = s.extends !== undefined ? extendedName(s.extends) : undefined;
    if (base !== undefined) bases.set(s.name, base);
    else bases.delete(s.name);
    declared.set(s.name, privateNames(s.members));
  }
  let rewrites = new Rewrites();
  for (const s of program) {
    if (s.kind !== "class" || s.name === undefined) continue;
    let inherited = new Set<string>();
    let seen = new Set<string>();
    let b = bases.get(s.name);
    while (b !== undefined) {
      const at = b;
      if (!declared.has(at) || seen.has(at)) break;
      seen.add(at);
      const names = declared.get(at)!;
      for (const n of names) inherited.add(n);
      b = bases.get(at);
    }
    const own = declared.get(s.name)!;
    let renamed = new Map<string, string>();
    for (const name of own)
      if (inherited.has(name)) renamed.set(name, `${name}@${s.name}`);
    if (renamed.size > 0) renamePrivate(rewrites, s.members, renamed);
  }
  rebuiltStmts(program, rewrites);
}

// The class an `extends` names, with or without type arguments.
function extendedName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "instantiation" && e.expr.kind === "ident") return e.expr.name;
  return undefined;
}

function copyScope(scope: Ref<Map<string, Type>>): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [n, t] of scope) out.set(n, t);
  return out;
}

function privateNames(members: Ref<ClassMember[]>): string[] {
  let names: string[] = [];
  for (const m of members) {
    const name = plainName(m);
    if (name !== undefined && name.startsWith("#")) names.push(name);
  }
  return names;
}

// Any name `renamed` holds is the private member's: a member's, one an implementation lists its
// overload signatures by, or one reached through `.`.
function renamePrivate(
  rewrites: Mut<Rewrites>,
  members: Ref<ClassMember[]>,
  renamed: Ref<Map<string, string>>,
): void {
  for (const m of members) {
    walk({ of: "classMember", node: m }, (n) => {
      if (n.of === "classMember") {
        const c = n.node;
        const name = plainName(c);
        const to = name !== undefined ? renamed.get(name) : undefined;
        if (to === undefined) return;
        if (c.kind === "method") {
          let method = { ...c, name: to };
          if (c.overloadNames !== undefined)
            method.overloadNames = c.overloadNames.map(
              (o) => renamed.get(o) ?? o,
            );
          rewrites.replaceClassMember(c, method);
        } else if (c.kind === "field")
          rewrites.replaceClassMember(c, { ...c, name: to });
        else if (c.kind === "get" || c.kind === "set")
          rewrites.replaceClassMember(c, { ...c, name: to });
      } else if (n.of === "expr") {
        const e = n.node;
        if (e.kind !== "member" && e.kind !== "privateName") return;
        const to = renamed.get(e.name);
        if (to === undefined) return;
        if (e.kind === "member") rewrites.replace(e, { ...e, name: to });
        else rewrites.replace(e, { ...e, name: to });
      }
    });
  }
}

// A private name as written, without the class a subclass's own copy of it is renamed for, or
// the synthetic prefix of an auto-accessor's backing field.
export const shownName = (name: string) =>
  name.startsWith("#__accessor_")
    ? name.slice(12).replace(/@.*$/, "")
    : name.startsWith("#")
      ? name.replace(/@.*$/, "")
      : name;

// Links a derived class to the base it embeds. Its constructor must start with
// `super(...)`, which fills the embedded base, and then assigns its own initializers. Without
// a constructor of its own it passes its arguments on to the base's.
// `globals` holds what each name of the class's scope means as one of the program's types, and
// `failed` why a name that isn't one couldn't be resolved, for when it is needed after all.
/** @throws {CompileError} */
export function extend(
  tables: Mut<Tables>,
  classId: ClassId,
  baseId: ClassId,
  globals: Map<string, Type>,
  failed: Ref<Map<string, CompileError>>,
): void {
  let linked = tables.arenas.classMut(classId);
  linked.base = baseId;
  const classType = tables.arenas.classOf(classId).type;
  let record = tables.typing.rec(classType);
  record.base = tables.arenas.classOf(baseId).type;
  tables.typing.setRec(classType, record);
  // A name that isn't one of the program's types hides nothing.
  let named = tables.arenas.classMut(classId);
  named.globals = globals;
  const c = tables.arenas.classOf(classId);
  for (const b of chainFrom(tables.arenas, baseId)) {
    const of = tables.arenas.classOf(b);
    for (const f of c.fields) {
      if (of.fields.some((g) => g.name === f.name)) {
        throw catalogued(
          "E0704",
          "classes.fieldInBase",
          [f.name, tables.typing.rec(of.type).name],
          f.start,
          f.end,
        );
      }
    }
  }
  const ctorId = c.constructor;
  const preludeLength = c.prelude.length;
  if (
    tables.arenas
      .classNodeOf(classId)
      .members.some((m) => m.kind === "constructor")
  ) {
    // Its parameters' defaults are bound first, since `super(...)` may read them.
    const defaults = superAt(tables, ctorId, preludeLength);
    const tree = tables.arenas.bodyOf(ctorId).tree;
    let prelude = tables.arenas.takeTree(tree);
    let tail = prelude.splice(preludeLength as i64);
    let body = tail.splice(0, defaults as i64);
    body.push(tail.shift()!);
    append(body, prelude);
    append(body, tail);
    tables.arenas.setTree(tree, body);
    return;
  }
  inheritConstructor(tables, classId, baseId, failed);
}

// What a name of a class's scope means as one of the program's types, or why it means none.
/** @throws {CompileError} */
function globalOf(
  c: Ref<ClassInfo>,
  failed: Ref<Map<string, CompileError>>,
  name: string,
): Type {
  const t = c.globals !== undefined ? c.globals.get(name) : undefined;
  if (t !== undefined) return t;
  const error = failed.get(name);
  assert(
    error !== undefined,
    "internal error: a class's scope name was never resolved",
  );
  throw error;
}

// A derived class without a constructor of its own passes its arguments on to the base's.
/** @throws {CompileError} */
function inheritConstructor(
  tables: Mut<Tables>,
  classId: ClassId,
  baseId: ClassId,
  failed: Ref<Map<string, CompileError>>,
): void {
  const c = tables.arenas.classOf(classId);
  const base = tables.arenas.classOf(baseId);
  const ctorId = c.constructor;
  // The base's parameters are typed in its scope, where a name may mean something other than it
  // does here: one of its own type parameters, or a type this class's type parameter hides. Each
  // such name is renamed apart into this constructor's own scope, standing for what it means there.
  const baseCtor = tables.arenas.bodyOf(base.constructor);
  const ownCtor = tables.arenas.bodyOf(ctorId);
  const span = { start: ownCtor.start, end: ownCtor.end };
  const baseName = tables.typing.rec(base.type).name;
  let used = new Set<string>();
  for (const p of baseCtor.params)
    if (p.type !== undefined) refNames({ of: "typeNode", node: p.type }, used);
  let names = new Map<string, string>();
  for (const n of used)
    if (
      (baseCtor.scope !== undefined && baseCtor.scope.has(n)) ||
      c.scope.has(n)
    )
      names.set(n, apartName(n, baseName));
  let scope: Map<string, Type> | undefined = undefined;
  if (names.size > 0) {
    let s = new Map<string, Type>();
    for (const [n, t] of c.scope) s.set(n, t);
    for (const [n, to] of names) {
      const there =
        baseCtor.scope !== undefined ? baseCtor.scope.get(n) : undefined;
      s.set(to, there !== undefined ? there : globalOf(c, failed, n));
    }
    scope = s;
  }
  // Copies, so each constructor has its own parameters, and none of them is a property here.
  let params: Param[] = [];
  let defaulted: [Param, { name: string; empty: boolean }][] = [];
  for (const p of baseCtor.params) {
    let copy =
      names.size > 0 && p.type !== undefined
        ? apartParam(tables.ids, p, names)
        : cloneParam(p);
    copy.id = nextId(tables.ids);
    copy.modifiers = [];
    const declared = tables.defaulted.get(p);
    if (declared !== undefined) defaulted.push([cloneParam(copy), declared]);
    params.push(copy);
  }
  while (defaulted.length > 0) {
    const entry = defaulted.shift()!;
    tables.defaulted.set(cloneParam(entry[0]), {
      name: entry[1].name,
      empty: entry[1].empty,
    });
  }
  // A rest parameter is passed on spread, to be packed into the base's again.
  let args: Expr[] = [];
  for (const p of params) {
    assert(
      p.pattern.kind === "ident",
      "internal error: a base constructor's parameter is not a name",
    );
    const name: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name: p.pattern.name,
      start: p.start,
      end: p.end,
    };
    args.push(
      p.rest
        ? {
            id: nextId(tables.ids),
            kind: "spread",
            value: name,
            start: p.start,
            end: p.end,
          }
        : name,
    );
  }
  const call: Expr = {
    id: nextId(tables.ids),
    kind: "call",
    callee: { id: nextId(tables.ids), kind: "super", ...span },
    typeArgs: [],
    args,
    optional: false,
    ...span,
  };
  let body: Stmt[] = [
    { id: nextId(tables.ids), kind: "expr", expr: call, ...span },
  ];
  for (const st of c.prelude) body.push(cloneStmt(st));
  const { access, accessOf } = tables.arenas.bodyOf(base.constructor);
  const baseThrows =
    tables.arenas.bodyOf(base.constructor).throws !== undefined
      ? cloneTypeNode(tables.arenas.bodyOf(base.constructor).throws!)
      : undefined;
  const declaring = accessOf ?? base.type;
  let ctor = tables.arenas.bodyMut(ctorId);
  if (access !== undefined) {
    ctor.access = access;
    ctor.accessOf = declaring;
  }
  if (baseThrows !== undefined) ctor.throws = baseThrows;
  if (scope !== undefined) ctor.scope = scope;
  ctor.params = params;
  const tree = ctor.tree;
  tables.arenas.setTree(tree, body);
}

// Where a derived constructor's `super(...)` is, after the prelude and the parameters' defaults:
// how many defaults come before it.
/** @throws {CompileError} */
function superAt(
  tables: Ref<Tables>,
  ctorId: BodyId,
  preludeLength: usize,
): usize {
  const ctor = tables.arenas.bodyOf(ctorId);
  const body = tables.arenas.treeOf(ctor.tree);
  let at = preludeLength;
  while (at < body.length && tables.prologues.has(body[at]!)) at++;
  if (at >= body.length || !callsSuper(body[at]!)) {
    throw catalogued("E0703", "classes.superFirst", [], ctor.start, ctor.end);
  }
  return at - preludeLength;
}

function callsSuper(st: Ref<Stmt>): boolean {
  return (
    st.kind === "expr" &&
    st.expr.kind === "call" &&
    st.expr.callee.kind === "super"
  );
}

// Gives the first class of a chain to declare a disposer the field `LIVE`, once its bases are
// linked. No constructor assigns it: `new` sets it when the constructor has returned.
/** @throws {CompileError} */
export function markLive(tables: Mut<Tables>, classId: ClassId): void {
  const c = tables.arenas.classOf(classId);
  const own = c.methods.get(DISPOSE);
  if (own === undefined) return;
  // A base whose disposer reaches an abstract member is run as each subclass's copy of it, which a
  // disposer written in the subclass would replace rather than run before.
  if (tables.arenas.bodyOf(own).copyOf === undefined) {
    for (const b of chainFrom(tables.arenas, c.base)) {
      const theirs = tables.arenas.classOf(b).methods.get(DISPOSE);
      if (
        theirs === undefined ||
        tables.arenas.bodyOf(theirs).template !== true
      )
        continue;
      const at = tables.arenas.bodyOf(own);
      throw catalogued(
        "E0704",
        "classes.disposeOverTemplate",
        [
          tables.typing.rec(c.type).name,
          tables.typing.rec(tables.arenas.classOf(b).type).name,
        ],
        at.start,
        at.end,
      );
    }
  }
  if (
    c.base !== undefined &&
    tables.typing.disposable(tables.arenas.classOf(c.base).type)
  )
    return;
  const at = {
    start: tables.arenas.classNodeOf(classId).start,
    end: tables.arenas.classNodeOf(classId).end,
  };
  const field: FieldDecl = {
    name: LIVE,
    type: {
      id: nextId(tables.ids),
      kind: "ref",
      name: "boolean",
      args: [],
      ...at,
    },
    init: undefined,
    access: "private",
    readonly: false,
    ...at,
  };
  let info = tables.arenas.classMut(classId);
  info.fields.push(field);
}

// Links a class to the Map or Set it extends, held in the field `EMBEDDED`. Its constructor's
// `super(...)` makes the collection, as `new Map<K, V>(...)` would; without a constructor of
// its own it makes an empty one.
/** @throws {CompileError} */
export function embed(
  tables: Mut<Tables>,
  classId: ClassId,
  kind: "Map" | "Set",
): void {
  const c = tables.arenas.classOf(classId);
  const node = tables.arenas.classNodeOf(classId);
  assert(
    node.extends !== undefined,
    "internal error: embedding a class that extends nothing",
  );
  const at = { start: node.extends.start, end: node.extends.end };
  let typeArgs: TypeNode[] = [];
  if (node.extends.kind === "instantiation")
    for (const t of node.extends.typeArgs) typeArgs.push(cloneTypeNode(t));
  const ctorId = c.constructor;
  const preludeLength = c.prelude.length;
  const explicit = node.members.some((m) => m.kind === "constructor");
  // JavaScript's constructor adds each entry through `this.set` or `this.add`, so an override of
  // it sees them; that runs once the fields are assigned, before the rest of the constructor.
  const adder = kind === "Set" ? "add" : "set";
  const overridden = c.methods.has(adder);
  const defaults = explicit ? superAt(tables, ctorId, preludeLength) : 0;
  const field: FieldDecl = {
    name: EMBEDDED,
    type: {
      id: nextId(tables.ids),
      kind: "ref",
      name: kind,
      args: cloneTypeNodes(typeArgs),
      ...at,
    },
    init: undefined,
    access: "private",
    readonly: false,
    ...at,
  };
  let info = tables.arenas.classMut(classId);
  info.embedded = kind;
  info.fields.unshift(field);
  info.required.add(EMBEDDED);
  const tree = tables.arenas.bodyOf(ctorId).tree;
  let prelude = tables.arenas.takeTree(tree);
  let tail = prelude.splice(preludeLength as i64);
  if (!explicit) {
    let body: Stmt[] = [made(tables.ids, kind, typeArgs, [], at, at)];
    append(body, prelude);
    tables.arenas.setTree(tree, body);
    return;
  }
  let body = tail.splice(0, defaults as i64);
  let first = tail.shift()!;
  const s = { start: first.start, end: first.end };
  let args: Expr[] =
    first.kind === "expr" && first.expr.kind === "call"
      ? first.expr.args.splice(0)
      : [];
  if (!overridden || args.length === 0) {
    body.push(made(tables.ids, kind, typeArgs, args, at, s));
    append(body, prelude);
    append(body, tail);
    tables.arenas.setTree(tree, body);
    return;
  }
  const loop = entriesLoop(tables.ids, kind, args.shift()!, s);
  body.push(made(tables.ids, kind, typeArgs, [], at, s));
  append(body, prelude);
  body.push(loop);
  append(body, tail);
  tables.arenas.setTree(tree, body);
}

// `for (const [key, value] of given) this.set(key, value)`, or `this.add(member)` for a Set.
function entriesLoop(
  ids: Mut<Ids>,
  kind: "Map" | "Set",
  given: Expr,
  s: Ref<Span>,
): Stmt {
  const at = { start: s.start, end: s.end };
  const adder = kind === "Set" ? "add" : "set";
  let names: string[] = kind === "Set" ? ["member"] : ["key", "value"];
  const target = entriesTarget(ids, kind, at);
  const left: Stmt = {
    id: nextId(ids),
    kind: "let",
    keyword: "const",
    declarations: [
      { id: nextId(ids), target, type: undefined, init: undefined, ...at },
    ],
    ...at,
  };
  let callArgs: Expr[] = [];
  for (const name of names)
    callArgs.push({ id: nextId(ids), kind: "ident", name, ...at });
  const call: Expr = {
    id: nextId(ids),
    kind: "call",
    callee: {
      id: nextId(ids),
      kind: "member",
      object: { id: nextId(ids), kind: "this", ...at },
      name: adder,
      optional: false,
      ...at,
    },
    typeArgs: [],
    args: callArgs,
    optional: false,
    ...at,
  };
  return {
    id: nextId(ids),
    kind: "forOf",
    await: false,
    left,
    right: given,
    body: [{ id: nextId(ids), kind: "expr", expr: call, ...at }],
    ...at,
  };
}

// What each entry is bound to: `member`, or `[key, value]`.
function entriesTarget(
  ids: Mut<Ids>,
  kind: "Map" | "Set",
  at: Ref<Span>,
): Pattern {
  if (kind === "Set")
    return {
      id: nextId(ids),
      kind: "ident",
      name: "member",
      start: at.start,
      end: at.end,
    };
  const id = nextId(ids);
  const key = nextId(ids);
  const value = nextId(ids);
  return {
    id,
    kind: "array",
    elements: [
      { id: key, kind: "ident", name: "key", start: at.start, end: at.end },
      { id: value, kind: "ident", name: "value", start: at.start, end: at.end },
    ],
    rest: undefined,
    start: at.start,
    end: at.end,
  };
}

// `this[EMBEDDED] = new Map<K, V>(args)`, at the span `s`.
function made(
  ids: Mut<Ids>,
  kind: "Map" | "Set",
  typeArgs: Ref<TypeNode[]>,
  args: Expr[],
  at: Ref<Span>,
  s: Ref<Span>,
): Stmt {
  const value: Expr = {
    id: nextId(ids),
    kind: "new",
    callee: {
      id: nextId(ids),
      kind: "ident",
      name: kind,
      start: at.start,
      end: at.end,
    },
    typeArgs: cloneTypeNodes(typeArgs),
    args,
    start: s.start,
    end: s.end,
  };
  return assignField(ids, EMBEDDED, value, { start: s.start, end: s.end });
}

function append(into: Mut<Stmt[]>, from: Stmt[]): void {
  while (from.length > 0) into.push(from.shift()!);
}

function cloneTypeNodes(ts: Ref<TypeNode[]>): TypeNode[] {
  let out: TypeNode[] = [];
  for (const t of ts) out.push(cloneTypeNode(t));
  return out;
}

// The names the types under `n` refer to without type arguments, added to `out`.
function refNames(n: AnyNode, out: Mut<Set<string>>): void {
  walk(n, (x) => {
    if (x.of === "typeNode") {
      const t = x.node;
      if (t.kind === "ref" && t.args.length === 0) out.add(t.name);
    }
  });
}

// Records renaming every type under `n` that `names` maps.
function renameRefs(
  rewrites: Mut<Rewrites>,
  n: AnyNode,
  names: Ref<Map<string, string>>,
): void {
  walk(n, (x) => {
    if (x.of === "typeNode") {
      const t = x.node;
      if (t.kind === "ref") {
        const to = names.get(t.name);
        if (to !== undefined) rewrites.replaceTypeNode(t, { ...t, name: to });
      }
    }
  });
}

// Copies with fresh ids, each type `names` maps renamed. The copy is renumbered before it is
// renamed, so what the renaming replaces is the copy's, never the original's.
function apartParam(
  ids: Mut<Ids>,
  p: Ref<Param>,
  names: Ref<Map<string, string>>,
): Param {
  const copy = renumberParam(cloneParam(p), () => nextId(ids));
  let rewrites = new Rewrites();
  renameRefs(rewrites, { of: "param", node: copy }, names);
  return rebuiltParam(copy, rewrites);
}

function apartStmts(
  ids: Mut<Ids>,
  body: Ref<Stmt[]>,
  names: Ref<Map<string, string>>,
): Stmt[] {
  let copy: Stmt[] = [];
  for (const st of body) copy.push(cloneStmt(st));
  copy = renumberStmts(copy, () => nextId(ids));
  let rewrites = new Rewrites();
  renameRefs(rewrites, { of: "stmts", node: copy }, names);
  rebuiltStmts(copy, rewrites);
  return copy;
}

function apartTypeNode(
  ids: Mut<Ids>,
  t: Ref<TypeNode>,
  names: Ref<Map<string, string>>,
): TypeNode {
  const copy = renumberTypeNode(cloneTypeNode(t), () => nextId(ids));
  let rewrites = new Rewrites();
  renameRefs(rewrites, { of: "typeNode", node: copy }, names);
  return rebuiltTypeNode(copy, rewrites);
}

// A name a base's member is renamed to in a derived class, apart from that class's own type
// parameters. It stands for a type the base names, an interface included, rather than for a type
// argument, so it never makes an instance a definition check.
const APART = " of ";
const apartName = (name: string, base: string) => `${name}${APART}${base}`;
export const isApart = (name: string) => name.includes(APART);

// A member of a class or of the bases it embeds, nearest first.
export function inherited<A extends Lifetime>(
  arenas: Ref<Arenas, A>,
  c: Ref<ClassInfo>,
  table: "methods" | "statics" | "getters" | "setters",
  name: string,
): Ref<Body, A> | undefined {
  const found = inheritedId(arenas, c, table, name);
  return found !== undefined ? arenas.bodyOf(found) : undefined;
}

export function inheritedId(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  table: "methods" | "statics" | "getters" | "setters",
  name: string,
): BodyId | undefined {
  let at: ClassId | undefined = c.classId;
  while (at !== undefined) {
    const b: Ref<ClassInfo> = arenas.classOf(at);
    const found =
      table === "methods"
        ? b.methods.get(name)
        : table === "statics"
          ? b.statics.get(name)
          : table === "getters"
            ? b.getters.get(name)
            : b.setters.get(name);
    if (found !== undefined) return found;
    at = b.base;
  }
  return undefined;
}

// The getter or the setter a class gives `name`. As in JavaScript, a class declaring one of the two
// hides both of its bases'. A copy of a base's member declares nothing.
export function accessorId(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  table: "getters" | "setters",
  name: string,
): BodyId | undefined {
  for (const at of chainFrom(arenas, c.classId)) {
    const b = arenas.classOf(at);
    const found = tableOf(b, table).get(name);
    if (found !== undefined) return found;
    const other = tableOf(b, table === "getters" ? "setters" : "getters").get(
      name,
    );
    if (other !== undefined && arenas.bodyOf(other).copyOf === undefined)
      return undefined;
  }
  return undefined;
}

// With embedding, a base's own use of `this.m` keeps reaching the base's `m`, where
// TypeScript would reach an override. Overriding such a member is an error rather than a
// silent change in meaning; overriding one the base never reaches through `this` is fine.
/** @throws {CompileError} */
export function checkOverrides(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  c: Ref<ClassInfo>,
): void {
  // A copied template is this class's only because a base declared it; the user wrote none of it.
  let own: [string, string, Span][] = [];
  for (const f of c.fields)
    own.push([f.name, "field", { start: f.start, end: f.end }]);
  for (const table of TABLES)
    for (const [name, id] of tableOf(c, table)) {
      const m = arenas.bodyOf(id);
      if (m.copyOf === undefined)
        own.push([name, memberKind(table), { start: m.start, end: m.end }]);
    }
  let templates: [string, BodyId][] = [];
  for (const b of chainFrom(arenas, c.base)) {
    const info = arenas.classOf(b);
    for (const table of TABLES)
      for (const [name, f] of tableOf(info, table))
        if (arenas.bodyOf(f).template === true) templates.push([name, f]);
  }
  for (const b of chainFrom(arenas, c.base)) {
    const info = arenas.classOf(b);
    const base = typing.rec(info.type).name;
    checkStaticKinds(arenas, c, info, base);
    for (const [name, kind, m] of own) {
      if (info.fields.some((f) => f.name === name))
        throw catalogued(
          "E0704",
          "classes.alreadyField",
          [name, base],
          m.start,
          m.end,
        );
      if (
        !info.methods.has(name) &&
        !info.getters.has(name) &&
        !info.setters.has(name)
      )
        continue;
      const accessor = info.getters.get(name) ?? info.setters.get(name);
      if (
        (kind === "method") !== info.methods.has(name) ||
        // An Error's 'stack' is a field in TypeScript, and only a getter here.
        (kind === "field" &&
          accessor !== undefined &&
          arenas.bodyOf(accessor).abstract !== true &&
          (name !== "stack" || arenas.bodyOf(accessor).start < STD_BASE))
      )
        throw otherKind(
          name,
          info.methods.has(name)
            ? "method"
            : info.getters.has(name)
              ? "getter"
              : "setter",
          base,
          kind,
          m,
          arenas
            .classNodeOf(info.classId)
            .members.some((x) =>
              usesOnThisIn({ of: "classMember", node: x }, name, false),
            ),
        );
      // A template reaches the override, through the copy this class gets. A base's own code
      // calling one reaches its own copy, and through it the base's member.
      let through = new Set<string>([name]);
      for (let grew = true; grew;) {
        grew = false;
        for (const t of templates) {
          if (through.has(t[0])) continue;
          const f = arenas.bodyOf(t[1]);
          let reaches = false;
          for (const n of through)
            if (usesOnThis(arenas.treeOf(f.tree), n, false)) reaches = true;
          if (!reaches) continue;
          through.add(t[0]);
          grew = true;
        }
      }
      // A template is known by its member's span, which its body keeps.
      let bodies = new Set<string>();
      for (const table of TABLES) {
        for (const f of tableOf(info, table).values()) {
          const fb = arenas.bodyOf(f);
          if (fb.template === true) bodies.add(`${fb.start}:${fb.end}`);
        }
      }
      let via: string | undefined = undefined;
      for (const n of through) {
        if (via !== undefined) break;
        for (const member of arenas.classNodeOf(info.classId).members) {
          if (hasBody(member) && bodies.has(`${member.start}:${member.end}`))
            continue;
          if (usesOnThisIn({ of: "classMember", node: member }, n, false)) {
            via = n;
            break;
          }
        }
      }
      if (via === name) {
        throw catalogued(
          "E0704",
          "classes.overrideThroughThis",
          [name, base],
          m.start,
          m.end,
        );
      }
      if (via !== undefined) {
        throw catalogued(
          "E0704",
          "classes.overrideThroughMember",
          [name, base, via],
          m.start,
          m.end,
        );
      }
    }
  }
}

// A method stands apart from fields and accessors, and a field from accessors that have a body, so
// one of another kind in a subclass would leave the base's in use: a call would run it, or a read
// in the base would give it.
function otherKind(
  name: string,
  theirs: string,
  base: string,
  ours: string,
  at: Ref<Span>,
  reached: boolean,
): CompileError {
  // One the base names through `this` can't be overridden by its own kind either.
  return catalogued(
    "E0704",
    reached ? "classes.otherKindReached" : "classes.otherKind",
    [shownName(name), theirs, base, ours],
    at.start,
    at.end,
  );
}

// The static members of `c` against those of `base`, as `checkOverrides` checks an instance's.
/** @throws {CompileError} */
function checkStaticKinds(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  base: Ref<ClassInfo>,
  baseName: string,
): void {
  let own: [string, Span][] = [];
  for (const f of c.staticFields.values())
    own.push([f.name, { start: f.start, end: f.end }]);
  for (const [name, id] of c.statics) {
    const m = arenas.bodyOf(id);
    own.push([name.replace(/^[gs]et /, ""), { start: m.start, end: m.end }]);
  }
  for (const [name, at] of own) {
    const ours = staticKind(c, name);
    const theirs = staticKind(base, name);
    if (ours === undefined || theirs === undefined) continue;
    if ((ours === "static method") !== (theirs === "static method"))
      throw otherKind(name, theirs, baseName, ours, at, false);
  }
}

function staticKind(c: Ref<ClassInfo>, name: string): string | undefined {
  if (c.statics.has(name)) return "static method";
  if (c.statics.has(`get ${name}`)) return "static getter";
  if (c.statics.has(`set ${name}`)) return "static setter";
  return c.staticFields.has(name) ? "static field" : undefined;
}

// TypeScript's rule: a member written `override` must replace one of its bases'.
/** @throws {CompileError} */
export function checkOverrideModifiers(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  c: Ref<ClassInfo>,
): void {
  const name = typing.rec(c.type).name;
  for (const o of c.overrides) {
    if (c.baseName === undefined && c.embedded === undefined)
      throw catalogued(
        "E0704",
        "classes.overrideNoBase",
        [o.name, name],
        o.start,
        o.end,
      );
    if (!hasMember(arenas, c, o)) {
      throw catalogued(
        "E0704",
        o.static
          ? "classes.overrideNoStaticMember"
          : "classes.overrideNoMember",
        [o.name, c.embedded !== undefined ? c.embedded : (c.baseName ?? "")],
        o.start,
        o.end,
      );
    }
  }
}

function hasMember(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  o: Ref<Overridden>,
): boolean {
  for (const at of chainFrom(
    arenas,
    c.embedded !== undefined ? c.classId : c.base,
  )) {
    const b = arenas.classOf(at);
    if (
      b.embedded !== undefined &&
      !o.static &&
      (o.name === "size" ||
        (b.embedded === "Set"
          ? SET_METHODS.has(o.name)
          : MAP_METHODS.has(o.name)))
    )
      return true;
    if (at === c.classId) continue;
    const found = o.static
      ? b.statics.has(o.name) ||
        b.statics.has(`get ${o.name}`) ||
        b.statics.has(`set ${o.name}`) ||
        b.staticFields.has(o.name)
      : b.methods.has(o.name) ||
        b.getters.has(o.name) ||
        b.setters.has(o.name) ||
        b.fields.some((f) => f.name === o.name);
    if (found) return true;
  }
  return false;
}

const TABLES = ["methods", "getters", "setters"] as const;
function memberKind(table: Table): string {
  return table === "methods"
    ? "method"
    : table === "getters"
      ? "getter"
      : "setter";
}

// An abstract base's members that reach one of its abstract members through `this`, directly or
// through another such member, become templates. A concrete class must implement every abstract
// member, and gets its own copy of each template, which sees `this` as the concrete class, so
// `this.area()` there runs the concrete class's `area`.
/** @throws {CompileError} */
export function implementAbstracts(
  tables: Mut<Tables>,
  classId: ClassId,
): void {
  const chain = chainFrom(tables.arenas, classId);
  for (let i = chain.length; i > 0; i--)
    if (tables.arenas.classNodeOf(chain[i - 1]!).abstract)
      markTemplates(tables, chain[i - 1]!);
  if (tables.arenas.classNodeOf(classId).abstract) return;
  checkAbstracts(tables.arenas, tables.typing, classId, chain);
  copyInherited(tables, classId, chain, true);
}

// A concrete class implements every abstract member of its bases, as visibly as declared.
/** @throws {CompileError} */
function checkAbstracts(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  classId: ClassId,
  chain: Ref<ClassId[]>,
): void {
  const c = arenas.classOf(classId);
  let missing: string[] = [];
  for (let i: usize = 1; i < chain.length; i++) {
    const b = arenas.classOf(chain[i]!);
    for (const a of b.abstracts) {
      const found = inherited(arenas, c, a.table, a.name)!;
      if (found.abstract !== true) continue;
      let field = false;
      if (a.table !== "methods")
        for (const at of chain)
          if (
            arenas
              .classOf(at)
              .fields.some(
                (f) =>
                  f.name === a.name && (a.table !== "setters" || !f.readonly),
              )
          )
            field = true;
      if (field) continue;
      const named = `${a.field === true ? "field" : memberKind(a.table)} '${a.name}' of '${typing.rec(b.type).name}'`;
      if (!missing.includes(named)) missing.push(named);
    }
  }
  if (missing.length > 0)
    throw catalogued(
      "E0701",
      "classes.missingAbstract",
      [typing.rec(c.type).name, missing.join(", ")],
      arenas.classNodeOf(classId).start,
      arenas.classNodeOf(classId).end,
    );
  for (let i: usize = 1; i < chain.length; i++) {
    const b = arenas.classOf(chain[i]!);
    for (const a of b.abstracts) {
      const f = inherited(arenas, c, a.table, a.name)!;
      if (
        f.abstract !== true &&
        (f.access === "private" ||
          (f.access === "protected" && a.access === "public"))
      ) {
        throw catalogued(
          "E0701",
          a.access === "public"
            ? "classes.implementsPublic"
            : "classes.implementsProtected",
          [a.name, typing.rec(b.type).name],
          f.start,
          f.end,
        );
      }
      if (f.abstract === true && a.table !== "methods") {
        let found = false;
        for (const at of chain) {
          for (const d of arenas.classOf(at).fields) {
            if (d.name !== a.name) continue;
            found = true;
            if (
              d.access === "private" ||
              (d.access === "protected" && a.access === "public")
            ) {
              throw catalogued(
                "E0701",
                a.access === "public"
                  ? "classes.implementsPublic"
                  : "classes.implementsProtected",
                [a.name, typing.rec(b.type).name],
                d.start,
                d.end,
              );
            }
            break;
          }
          if (found) break;
        }
      }
    }
  }
}

// A member whose return type names `this` gives the receiver's own class, so a subclass that
// doesn't override it gets its own copy, checked with `this` as the subclass.
export function copySelfTyped(tables: Mut<Tables>, classId: ClassId): void {
  if (tables.arenas.classNodeOf(classId).abstract) return;
  const chain = chainFrom(tables.arenas, classId);
  copyInherited(tables, classId, chain, false);
}

// Gives a class its own copy of each member its bases in `chain` declare that it doesn't
// override: their templates, or their members typed with `this`.
function copyInherited(
  tables: Mut<Tables>,
  classId: ClassId,
  chain: Ref<ClassId[]>,
  templates: boolean,
): void {
  let wanted: [Table, string, BodyId][] = [];
  for (let i: usize = 1; i < chain.length; i++) {
    const b = tables.arenas.classOf(chain[i]!);
    if (templates && !tables.arenas.classNodeOf(chain[i]!).abstract) continue;
    for (const table of TABLES) {
      for (const [name, f] of tableOf(b, table)) {
        const nearest = inherited(
          tables.arenas,
          tables.arenas.classOf(classId),
          table,
          name,
        )!;
        const body = tables.arenas.bodyOf(f);
        const copied = templates ? body.template === true : selfTyped(body);
        if (copied && (nearest.copyOf ?? nearest.bodyId) === f)
          wanted.push([table, name, f]);
      }
    }
  }
  for (const w of wanted) {
    const nearest = inherited(
      tables.arenas,
      tables.arenas.classOf(classId),
      w[0],
      w[1],
    )!;
    if ((nearest.copyOf ?? nearest.bodyId) !== w[2]) continue;
    const copy = copyFor(tables, classId, w[2]);
    setIn(tables.arenas.classMut(classId), w[0], w[1], copy);
  }
}

export function selfTyped(f: Ref<Body>): boolean {
  if (f.self === undefined || f.self.constructor || f.returnType === undefined)
    return false;
  let found = false;
  walk({ of: "typeNode", node: f.returnType }, (n) => {
    if (n.of === "typeNode") {
      const t = n.node;
      if (t.kind === "ref" && t.name === "this" && t.args.length === 0)
        found = true;
    }
  });
  return found;
}

// A concrete class's copy of a template, made once: its own member when nothing overrides it,
// and what `super.name()` runs in the class either way. Its body was written in the base, so a
// type name there that this class's own type parameter would hide, one of the base's type
// parameters or a type of the program, is renamed apart in a copy of the body, standing for what
// it means in the base. Only `this`, through `self`, means this class.
export function copyFor(
  tables: Mut<Tables>,
  classId: ClassId,
  bodyId: BodyId,
): BodyId {
  const made = tables.arenas.classOf(classId).copies.get(bodyId);
  if (made !== undefined) return made;
  // A call runs the signature it picks, which calls the implementation in turn.
  const { overloads: signatures } = tables.arenas.bodyOf(bodyId);
  const written: BodyId[] = signatures !== undefined ? signatures.slice() : [];
  let overloads: BodyId[] = [];
  for (const o of written) overloads.push(copyFor(tables, classId, o));
  const c = tables.arenas.classOf(classId);
  const f = tables.arenas.bodyOf(bodyId);
  assert(
    f.owner !== undefined && f.self !== undefined,
    "internal error: copying a member of no class",
  );
  let used = new Set<string>();
  if (f.returnType !== undefined)
    refNames({ of: "typeNode", node: f.returnType }, used);
  for (const p of f.params) refNames({ of: "param", node: p }, used);
  refNames({ of: "stmts", node: tables.arenas.treeOf(f.tree) }, used);
  const ownerName = tables.typing.rec(f.owner).name;
  let names = new Map<string, string>();
  for (const n of used) {
    if (
      c.scope.has(n) &&
      ((f.scope !== undefined && f.scope.has(n)) ||
        (c.globals !== undefined && c.globals.has(n)))
    )
      names.set(n, apartName(n, ownerName));
  }
  let scope = new Map<string, Type>();
  for (const [n, t] of c.scope) scope.set(n, t);
  if (f.scope !== undefined)
    for (const [n, t] of f.scope) if (!c.scope.has(n)) scope.set(n, t);
  for (const [n, to] of names) {
    const there = f.scope !== undefined ? f.scope.get(n) : undefined;
    scope.set(to, there !== undefined ? there : c.globals!.get(n)!);
  }
  let copy = {
    ...cloneSignature(f),
    body: writtenStatements(tables.arenas, f),
  };
  copy.name = `${memberStem(tables.names, tables.typing.rec(c.type).name)}.${f.name}`;
  copy.self = receiverFor(f.self, c.type);
  copy.owner = c.type;
  copy.declared = f.owner;
  copy.scope = scope;
  copy.template = undefined;
  copy.copyOf = bodyId;
  copy.id = nextId(tables.ids);
  if (overloads.length > 0) copy.overloads = overloads;
  // Whether a `!` can fail is marked on its node, and one subclass's type arguments may answer
  // otherwise than another's. So may what is read before a pause be settled otherwise.
  const marked =
    holdsPause({ of: "stmts", node: copy.body }) ||
    holdsNode(
      { of: "stmts", node: copy.body },
      (n) => n.of === "expr" && n.node.kind === "nonNull",
    );
  if (names.size > 0 || marked)
    renumbered(tables.ids, tables.defaulted, tables.prologues, f, copy, names);
  const added = tables.arenas.addBody(copy).bodyId;
  let info = tables.arenas.classMut(classId);
  info.copies.set(bodyId, added);
  return added;
}

// What a class runs for a method, its own or a base's: a base's that takes its object over drops the
// base's part alone, so where a class extending that base has a disposer, which runs on the whole
// of the object, the class gets its own copy, which takes over and drops the whole.
export function wholeOf(
  tables: Mut<Tables>,
  classId: ClassId,
  bodyId: BodyId,
): BodyId {
  const { self, owner } = tables.arenas.bodyOf(bodyId);
  if (self === undefined || self.owned !== true) return bodyId;
  for (const at of chainFrom(tables.arenas, classId)) {
    const type = tables.arenas.classOf(at).type;
    if (type === owner) return bodyId;
    if (tables.typing.rec(type).disposes === true)
      return copyFor(tables, classId, bodyId);
  }
  return bodyId;
}

// Gives `copy` its own nodes, made from `f`'s with fresh ids and each type `names` maps renamed,
// keeping which parameters had defaults and which statements are prologue.
function renumbered(
  ids: Mut<Ids>,
  defaulted: Mut<Tables["defaulted"]>,
  prologues: Mut<Tables["prologues"]>,
  f: Ref<Body>,
  copy: Mut<Body & { body: Stmt[] }>,
  names: Ref<Map<string, string>>,
): void {
  const written = copy.body.splice(0);
  copy.body = apartStmts(ids, written, names);
  let params: Param[] = [];
  for (const p of f.params) params.push(apartParam(ids, p, names));
  copy.params = params;
  if (f.returnType !== undefined)
    copy.returnType = apartTypeNode(ids, f.returnType, names);
  for (let i: usize = 0; i < f.params.length; i++) {
    const declared = defaulted.get(f.params[i]!);
    if (declared !== undefined)
      defaulted.set(cloneParam(copy.params[i]!), {
        name: declared.name,
        empty: declared.empty,
      });
  }
  for (let i: usize = 0; i < written.length; i++)
    if (prologues.has(written[i]!)) prologues.add(cloneStmt(copy.body[i]!));
}

// A generic function's body for one instance alone, with nodes of its own, so what the instance's
// check lowers differently from another's, as `o[k]` reading the field its own `K` names, is kept
// apart from theirs.
export function instanceCopy(tables: Mut<Tables>, bodyId: BodyId): BodyId {
  const f = tables.arenas.bodyOf(bodyId);
  let copy = {
    ...cloneSignature(f),
    body: writtenStatements(tables.arenas, f),
  };
  copy.copyOf = bodyId;
  copy.id = nextId(tables.ids);
  renumbered(
    tables.ids,
    tables.defaulted,
    tables.prologues,
    f,
    copy,
    new Map<string, string>(),
  );
  return tables.arenas.addBody(copy).bodyId;
}

// Statements with fresh ids, what was marked on their nodes before any check of them carried over
// and the calls a check of them recorded for the whole program forgotten. `firstTypes` holds the
// types this check found for its `let`s, by their nodes' ids.
export function freshNodes(
  tables: Mut<Tables>,
  statements: Stmt[],
  firstTypes: Mut<Map<usize, Type>>,
): Stmt[] {
  const made = renumberWithIds(statements, () => nextId(tables.ids));
  const ids: Ref<Map<usize, usize>> = made.ids;
  tables.nestedFunctions.carry(ids);
  tables.arrowNames.carry(ids);
  tables.defaulted.carry(ids);
  tables.fallbacks.carry(ids);
  tables.renamed.carry(ids);
  tables.declaredTypes.carry(ids);
  tables.prologues.carry(ids);
  tables.arrowValues.carry(ids);
  tables.generated.carry(ids);
  const found = [...firstTypes];
  for (const [from, type] of found) {
    const to = ids.get(from);
    if (to !== undefined) firstTypes.set(to, type);
  }
  for (const id of ids.keys()) {
    tables.routes.deleteId(id);
    tables.served.delete(id);
    tables.links.delete(id);
    tables.routerAuth.delete(id);
  }
  return made.tree;
}

// Puts into a generic body's statements as written what checking its definition decided for every
// instance, by their nodes' ids: a `!` marked redundant or not, a wrapper taken off its place and a
// destructuring default left out.
export function decided(tables: Ref<Tables>, statements: Mut<Stmt[]>): void {
  let marks = new Rewrites();
  walk({ of: "stmts", node: statements }, (n) => {
    if (n.of === "pattern" && n.node.kind === "default") {
      if (tables.droppedDefaults.has(n.node.id))
        marks.replacePattern(n.node, clonePattern(n.node.target));
    }
    if (n.of !== "expr") return;
    const now = decidedExpr(tables, n.node);
    if (now !== undefined) marks.replaceAt(idOfExpr(n.node), now);
  });
  rebuiltStmts(statements, marks);
}

function decidedExpr(tables: Ref<Tables>, e: Ref<Expr>): Expr | undefined {
  const now = tables.rewrites.rewritten(e);
  if (now === undefined) return undefined;
  if (e.kind === "nonNull") {
    if (now.kind !== "nonNull" || now.redundant === undefined) return undefined;
    return { ...e, redundant: now.redundant };
  }
  if (e.kind !== "as" && e.kind !== "satisfies") return undefined;
  if (!tables.unwrapped.has(e.id) || now.kind === e.kind) return undefined;
  return decidedExpr(tables, e.expr) ?? cloneExpr(e.expr);
}

// A body for one instance of the function `bodyId` is, made from its statements as written.
export function writtenCopy(
  tables: Mut<Tables>,
  bodyId: BodyId,
  statements: Stmt[],
  firstTypes: Mut<Map<usize, Type>>,
): BodyId {
  const body = freshNodes(tables, statements, firstTypes);
  const f = tables.arenas.bodyOf(bodyId);
  let copy = { ...cloneSignature(f), body };
  copy.copyOf = f.copyOf ?? bodyId;
  // It keeps the body's node id, which the arena would otherwise find the body by.
  copy.bodyId = (tables.arenas.bodyCount() + 1) as BodyId;
  return tables.arenas.addBody(copy).bodyId;
}

// A copy of a body's statements, keeping their nodes' ids, for a copy of the body. Those a generic
// class's instances share may hold what the first to be checked lowered, so a copy of them is made
// from the class as written.
function writtenStatements(arenas: Ref<Arenas>, f: Ref<Body>): Stmt[] {
  if (f.member !== undefined)
    for (let at: usize = 1; at <= arenas.classNodeCount(); at++)
      for (const m of arenas.classNodeAtPlace(at).members)
        if (
          m.id === f.member &&
          (m.kind === "method" || m.kind === "get" || m.kind === "set")
        ) {
          const body: Ref<Stmt[] | undefined> = m.body;
          if (body !== undefined) return cloneStmts(body);
        }
  return cloneStmts(arenas.treeOf(f.tree));
}

// A body's receiver as a body of `type` has it.
function receiverFor(
  self: Ref<NonNullable<Body["self"]>>,
  type: ClassType,
): NonNullable<Body["self"]> {
  let out: NonNullable<Body["self"]> = {
    type,
    constructor: self.constructor,
    mutable: self.mutable,
  };
  if (self.owned !== undefined) out.owned = self.owned;
  if (self.interior === true) out.interior = true;
  if (self.explicit === true) out.explicit = true;
  if (self.refAt !== undefined) out.refAt = self.refAt;
  return out;
}

// A copy of a body's signature, its statements left out, for reading while its arena changes.
export function cloneSignature(f: Ref<Body>): Body {
  let params: Param[] = [];
  for (const p of f.params) params.push(cloneParam(p));
  let out: Body = {
    id: f.id,
    start: f.start,
    end: f.end,
    bodyId: f.bodyId,
    name: f.name,
    params,
    tree: f.tree,
    returnType:
      f.returnType !== undefined ? cloneTypeNode(f.returnType) : undefined,
  };
  if (f.throws !== undefined) out.throws = cloneTypeNode(f.throws);
  if (f.generator !== undefined) out.generator = f.generator;
  if (f.async !== undefined) out.async = f.async;
  if (f.foreign !== undefined) out.foreign = f.foreign;
  if (f.variadic !== undefined) out.variadic = f.variadic;
  if (f.blocking !== undefined) out.blocking = f.blocking;
  if (f.noPanic !== undefined) out.noPanic = f.noPanic;
  if (f.hints !== undefined) out.hints = [...f.hints];
  if (f.probe !== undefined) out.probe = f.probe;
  if (f.weak !== undefined) out.weak = f.weak;
  if (f.init !== undefined) out.init = f.init;
  if (f.js !== undefined) out.js = cloneJsName(f.js);
  if (f.rust !== undefined)
    out.rust = {
      crate: f.rust.crate,
      path: f.rust.path,
      symbol: f.rust.symbol,
    };
  if (f.exported !== undefined) out.exported = f.exported;
  if (f.comptime !== undefined) out.comptime = f.comptime;
  if (f.typeParams !== undefined) {
    let typeParams: TypeParam[] = [];
    for (const p of f.typeParams) typeParams.push(cloneTypeParam(p));
    out.typeParams = typeParams;
  }
  if (f.accessor !== undefined) out.accessor = f.accessor;
  if (f.backingField !== undefined) out.backingField = f.backingField;
  if (f.scope !== undefined) {
    let scope = new Map<string, Type>();
    for (const [n, t] of f.scope) scope.set(n, t);
    out.scope = scope;
  }
  if (f.env !== undefined) out.env = [...f.env];
  if (f.replaces !== undefined) out.replaces = [...f.replaces];
  if (f.self !== undefined) out.self = receiverFor(f.self, f.self.type);
  if (f.overloads !== undefined) out.overloads = [...f.overloads];
  if (f.overloadNames !== undefined) out.overloadNames = [...f.overloadNames];
  if (f.signature !== undefined) out.signature = true;
  if (f.deprecated !== undefined)
    out.deprecated = { name: f.deprecated.name, note: f.deprecated.note };
  if (f.mustUse !== undefined) out.mustUse = f.mustUse;
  if (f.budget !== undefined) out.budget = f.budget;
  if (f.unstable !== undefined)
    out.unstable = {
      name: f.unstable.name,
      feature: f.unstable.feature,
      note: f.unstable.note,
    };
  if (f.owner !== undefined) out.owner = f.owner;
  if (f.access !== undefined) out.access = f.access;
  if (f.abstract !== undefined) out.abstract = true;
  if (f.template !== undefined) out.template = true;
  if (f.copyOf !== undefined) out.copyOf = f.copyOf;
  if (f.declared !== undefined) out.declared = f.declared;
  if (f.closure !== undefined) {
    let closure: NonNullable<Body["closure"]> = {
      parent: f.closure.parent,
      move: f.closure.move,
    };
    if (f.closure.value !== undefined)
      closure.value = cloneExpr(f.closure.value);
    if (f.closure.expected !== undefined) closure.expected = f.closure.expected;
    if (f.closure.unsafe !== undefined) closure.unsafe = f.closure.unsafe;
    if (f.closure.self !== undefined) closure.self = f.closure.self;
    if (f.closure.made !== undefined) closure.made = true;
    out.closure = closure;
  }
  return out;
}

// Marks an abstract class's templates, once its bases' are marked.
/** @throws {CompileError} */
function markTemplates(tables: Mut<Tables>, classId: ClassId): void {
  let names = new Set<string>();
  for (const at of chainFrom(tables.arenas, classId)) {
    const b = tables.arenas.classOf(at);
    for (const a of b.abstracts) names.add(a.name);
    for (const table of TABLES)
      for (const [name, f] of tableOf(b, table))
        if (tables.arenas.bodyOf(f).template === true) names.add(name);
  }
  for (let grew = true; grew;) {
    grew = false;
    for (const table of TABLES) {
      let marked: [string, BodyId][] = [];
      for (const [name, id] of tableOf(tables.arenas.classOf(classId), table)) {
        const f = tables.arenas.bodyOf(id);
        // `this` handed on as a value has the abstract class's type, which only a template's own
        // check may ever give a value: every instance made for an abstract class comes from
        // checking a template or a signature, and none is compiled.
        if (f.template === true) continue;
        let reaches = false;
        const body = tables.arenas.treeOf(f.tree);
        for (const n of names) if (usesOnThis(body, n, true)) reaches = true;
        if (!reaches && !thisEscapes(body)) continue;
        marked.push([name, id]);
      }
      for (const m of marked) {
        let f = tables.arenas.bodyMut(m[1]);
        f.template = true;
        names.add(m[0]);
        grew = true;
      }
    }
  }
  // While the base is built, the subclass that implements its abstract members isn't yet. A
  // constructor has no copies, so `this` there would be the abstract class's own value.
  const c = tables.arenas.classOf(classId);
  const constructor = tables.arenas.bodyOf(c.constructor);
  const built = tables.arenas.treeOf(constructor.tree);
  let early: string | undefined = undefined;
  for (const n of names)
    if (early === undefined && usesOnThis(built, n, true)) early = n;
  if (early !== undefined) {
    throw catalogued(
      "E0701",
      "classes.abstractReachedInConstructor",
      [tables.typing.rec(c.type).name, early],
      constructor.start,
      constructor.end,
    );
  }
  if (thisEscapes(built)) {
    throw catalogued(
      "E0701",
      "classes.abstractThisInConstructor",
      [tables.typing.rec(c.type).name],
      constructor.start,
      constructor.end,
    );
  }
}

// Whether a class embeds an abstract class declaring `name` abstract, or is one.
export function abstractIn(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  name: string,
): boolean {
  for (const at of chainFrom(arenas, c.classId))
    if (arenas.classOf(at).abstracts.some((a) => a.name === name)) return true;
  return false;
}

// Whether `this` appears as a value rather than only as the object of `this.member`.
function thisEscapes(body: Ref<Stmt[]>): boolean {
  let escapes = false;
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (escapes) return false;
    if (n.of !== "expr") return true;
    const e = n.node;
    if (e.kind === "member" && e.object.kind === "this") return false;
    if (e.kind === "this") escapes = true;
    return true;
  });
  return escapes;
}

// Whether any node under `stmts` is `this.name`, or with `viaSuper`, `super.name` too.
function usesOnThis(
  stmts: Ref<Stmt[]>,
  name: string,
  viaSuper: boolean,
): boolean {
  return usesOnThisIn({ of: "stmts", node: stmts }, name, viaSuper);
}

function usesOnThisIn(root: AnyNode, name: string, viaSuper: boolean): boolean {
  let used = false;
  walkWhile(root, (n) => {
    if (used) return false;
    if (n.of !== "expr") return true;
    const node = n.node;
    // An overload signature's call of its own class's implementation is the signature's, which an
    // override replaces along with it.
    if (node.kind === "call" && node.implementation === true) {
      for (const a of node.args)
        if (usesOnThisIn({ of: "expr", node: a }, name, viaSuper)) used = true;
      return false;
    }
    if (
      node.kind === "member" &&
      (node.object.kind === "this" ||
        (viaSuper && node.object.kind === "super")) &&
      node.name === name
    )
      used = true;
    return true;
  });
  return used;
}

// `this: Mut<this>` mutates the instance; `this: Ref<this>` only reads it, as the default does.
/** @throws {CompileError} */
export function mutates(p: Ref<Param>): boolean {
  if (wraps(p, "Mut") || wraps(p, "Own")) return true;
  if (wraps(p, "Ref") || changesWithin(p)) return false;
  throw unsupported("unsupported.receiversOtherThanThisRefThis", {
    start: p.start,
    end: p.end,
  });
}

// `this: Cell<this>`, which only std may write: the method changes the object, as a `Cell` is
// changed, while its caller lends the object read-only. What it returns borrows the object as a
// read-only method's result does, so std must keep whatever those results point at where it is.
export function changesWithin(p: Ref<Param>): boolean {
  return p.start >= STD_BASE && wraps(p, "Cell");
}

// `this: Own<this>` takes the object over: an owner may change it too.
export function owns(p: Ref<Param>): boolean {
  return wraps(p, "Own");
}

function wraps(p: Ref<Param>, name: string): boolean {
  return (
    p.type !== undefined &&
    p.type.kind === "ref" &&
    p.type.name === name &&
    p.type.args.length === 1 &&
    namesThis(p.type.args[0]!)
  );
}

function namesThis(t: Ref<TypeNode>): boolean {
  return t.kind === "ref" && t.name === "this";
}

// `this.name = value`, as a constructor statement at the span of what it came from.
function assignField(
  ids: Mut<Ids>,
  name: string,
  value: Expr,
  at: Ref<Span>,
): Stmt {
  const s = { start: at.start, end: at.end };
  const target: Expr = {
    id: nextId(ids),
    kind: "member",
    object: { id: nextId(ids), kind: "this", ...s },
    name,
    optional: false,
    ...s,
  };
  return {
    id: nextId(ids),
    kind: "expr",
    expr: { id: nextId(ids), kind: "assign", op: "=", target, value, ...s },
    ...s,
  };
}

// A member's access, from its modifiers or a `#` name. `readonly` is read by the caller.
/** @throws {CompileError} */
function modifiers(written: Ref<Modifier[]>, at: Span, name: string): Access {
  const other = written.find(
    (m) =>
      m !== "public" &&
      m !== "private" &&
      m !== "protected" &&
      m !== "readonly" &&
      m !== "override",
  );
  if (other !== undefined)
    throw unsupported("unsupported.modifiers", at, [other]);
  const list = written.filter((m) => m !== "readonly" && m !== "override");
  if (list.length > 1)
    throw catalogued("E0709", "classes.oneAccessibility", [], at.start, at.end);
  if (name.startsWith("#") && list.length > 0) {
    throw catalogued(
      "E0709",
      "classes.accessibilityPrivateName",
      [],
      at.start,
      at.end,
    );
  }
  if (name.startsWith("#")) return "private";
  const first = list.length > 0 ? list[0] : undefined;
  return first === "private"
    ? "private"
    : first === "protected"
      ? "protected"
      : "public";
}

function span(nodes: Span[]): Span {
  return { start: nodes[0]!.start, end: nodes.at(-1)!.end };
}

function firstParam(params: Ref<Param[]>): Ref<Param> | undefined {
  return params.length > 0 ? params[0] : undefined;
}

// A member's name when it is written as one rather than computed.
function plainName(m: Ref<ClassMember>): string | undefined {
  if (m.kind === "field")
    return typeof m.name === "string" ? m.name : undefined;
  if (m.kind === "method")
    return typeof m.name === "string" ? m.name : undefined;
  if (m.kind === "get" || m.kind === "set")
    return typeof m.name === "string" ? m.name : undefined;
  return undefined;
}

// A method's or accessor's name, refusing a computed one.
/** @throws {CompileError} */
function spelledName(m: Ref<ClassMember>): string {
  if (m.kind === "method" && typeof m.name !== "string")
    throw symbolKey(m.name);
  if ((m.kind === "get" || m.kind === "set") && typeof m.name !== "string")
    throw symbolKey(m.name);
  return plainName(m) ?? "";
}

// Whether a member is written with a body.
function hasBody(m: Ref<ClassMember>): boolean {
  if (m.kind === "method") return m.body !== undefined;
  if (m.kind === "constructor") return m.body !== undefined;
  if (m.kind === "get" || m.kind === "set") return m.body !== undefined;
  return m.kind === "staticBlock";
}

// A class and the bases it embeds, nearest first, starting from `from`.
export function chainFrom(
  arenas: Ref<Arenas>,
  from: ClassId | undefined,
): ClassId[] {
  let out: ClassId[] = [];
  let at = from;
  while (at !== undefined) {
    out.push(at);
    at = arenas.classOf(at).base;
  }
  return out;
}

type Table = "methods" | "getters" | "setters";

function tableOf(c: Ref<ClassInfo>, table: Table): Ref<Map<string, BodyId>> {
  return table === "methods"
    ? c.methods
    : table === "getters"
      ? c.getters
      : c.setters;
}

function setIn(
  c: Mut<ClassInfo>,
  table: Table,
  name: string,
  id: BodyId,
): void {
  if (table === "methods") c.methods.set(name, id);
  else if (table === "getters") c.getters.set(name, id);
  else c.setters.set(name, id);
}

// The message rejecting each kind of class member besides a field and the constructor, by its key.
function memberForm(kind: ClassMember["kind"]): string {
  return kind === "index"
    ? "unsupported.indexSignatures"
    : "unsupported.staticBlocks";
}

// Whether a type is written `T | undefined`, spelling out its `undefined` beside other members.
export function spellsUndefined(t: Ref<TypeNode>): boolean {
  if (t.kind !== "union") return false;
  let undefineds: usize = 0;
  for (const u of t.types)
    if (u.kind === "ref" && u.name === "undefined" && u.args.length === 0)
      undefineds++;
  return undefineds > 0 && undefineds < t.types.length;
}

// The name of the const a class's static blocks compute its block-assigned static fields into,
// which no source name can be.
export function staticBlockConst(className: string): string {
  return `${className}.{static}`;
}

// The static fields a static block gives their values: `static readonly` fields written with
// no initializer.
function blockAssigned(
  node: Ref<ClassNode>,
): { name: string; type: TypeNode | undefined; start: usize; end: usize }[] {
  let out: {
    name: string;
    type: TypeNode | undefined;
    start: usize;
    end: usize;
  }[] = [];
  for (const m of node.members) {
    if (
      m.kind !== "field" ||
      !m.modifiers.includes("static") ||
      m.init !== undefined ||
      m.optional
    )
      continue;
    const name: Ref<PropertyName> = m.name;
    if (typeof name === "string")
      out.push({
        name: `${name}`,
        type: m.type === undefined ? undefined : cloneTypeNode(m.type!),
        start: m.start,
        end: m.end,
      });
  }
  return out;
}

// A class's static blocks, in order, as one function run once while compiling, under the
// comptime rules. `this` in a block is the class. Each static field a block assigns is a local
// of the function, named as a read of the field is rewritten, so reads and writes in the blocks
// reach it; the function gives them as one object, which each field's const reads its field of,
// and gives nothing when no field is assigned. Undefined when the class has no static block.
/** @throws {CompileError} */
export function staticBlocks(
  ids: Mut<Ids>,
  node: Ref<ClassNode>,
  className: string,
): { body: Stmt[]; gives: boolean } | undefined {
  let blocks: Stmt[] = [];
  for (const m of node.members) {
    if (m.kind !== "staticBlock") continue;
    blocks.push({
      id: nextId(ids),
      kind: "block",
      body: renumberStmts(
        m.body.map((s) => cloneStmt(s)),
        () => nextId(ids),
      ),
      start: m.start,
      end: m.end,
    });
  }
  if (blocks.length === 0) return undefined;
  const fields = blockAssigned(node);
  const names = new Set<string>(fields.map((f) => f.name));
  let rewrites = new Rewrites();
  let assigned = new Set<string>();
  // `this` and `C.x` mean the class only in the blocks' own code and their arrows, not inside
  // a function or class written in them.
  walkWhile({ of: "stmts", node: blocks }, (n) => {
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (n.of === "classMember") return false;
    if (n.of !== "expr") return true;
    const e = n.node;
    if (e.kind === "function" || e.kind === "class") return false;
    if (
      e.kind === "assign" &&
      e.target.kind === "member" &&
      names.has(e.target.name) &&
      (e.target.object.kind === "this" ||
        (e.target.object.kind === "ident" &&
          e.target.object.name === className))
    )
      assigned.add(e.target.name);
    if (
      e.kind === "member" &&
      names.has(e.name) &&
      (e.object.kind === "this" ||
        (e.object.kind === "ident" && e.object.name === className))
    ) {
      rewrites.replace(e, {
        id: 0,
        kind: "ident",
        name: `${className}.${e.name}`,
        start: e.start,
        end: e.end,
      });
      return false;
    }
    if (e.kind === "this")
      rewrites.replace(e, {
        id: 0,
        kind: "ident",
        name: className,
        start: e.start,
        end: e.end,
      });
    return true;
  });
  rebuiltStmts(blocks, rewrites);
  for (const f of fields) {
    if (!assigned.has(f.name))
      throw catalogued(
        "E0706",
        "classes.staticReadonlyUnassigned",
        [shownName(f.name)],
        f.start,
        f.end,
      );
  }
  const at = { start: node.start, end: node.end };
  let body: Stmt[] = [];
  let props: ObjectProp[] = [];
  for (const f of fields) {
    const local = `${className}.${f.name}`;
    const target: Pattern = {
      id: nextId(ids),
      kind: "ident",
      name: local,
      start: f.start,
      end: f.end,
    };
    body.push({
      id: nextId(ids),
      kind: "let",
      keyword: "let",
      declarations: [
        {
          id: nextId(ids),
          target,
          type: cloneTypeNode(f.type!),
          init: undefined,
          start: f.start,
          end: f.end,
        },
      ],
      start: f.start,
      end: f.end,
    });
    props.push({
      id: nextId(ids),
      kind: "property",
      key: f.name,
      value: { id: nextId(ids), kind: "ident", name: local, ...at },
      ...at,
    });
  }
  for (const b of blocks) body.push(cloneStmt(b));
  if (fields.length === 0) return { body, gives: false };
  body.push({
    id: nextId(ids),
    kind: "return",
    value: { id: nextId(ids), kind: "object", props, ...at },
    ...at,
  });
  return { body, gives: true };
}

// What the `json <attribute> <field> <argument>` marks `@json.rename`, `@json.skip` and
// `@json.default` left among what a class derives say, by field.
function jsonMarks(derives: Ref<string[]>): JsonAttributes[] {
  let out: JsonAttributes[] = [];
  for (const mark of derives) {
    if (!mark.startsWith("json ")) continue;
    const parts = mark.split(" ");
    const attribute = parts[1]!;
    const field = parts[2]!;
    const argument = parts.slice(3).join(" ");
    let at: usize = 0;
    while (at < out.length && out[at]!.field !== field) at++;
    if (at === out.length) out.push({ field });
    if (attribute === "rename") out[at]!.key = argument;
    else if (attribute === "skip") out[at]!.skip = true;
    else if (attribute === "computed") out[at]!.computed = argument;
    else out[at]!.fallback = argument;
  }
  return out;
}

// Whether `at` is inside the class `node`. A member a macro made is placed apart from its class.
export function insideClass(node: Ref<ClassNode>, at: Ref<Span>): boolean {
  if (at.start >= node.start && at.end <= node.end) return true;
  for (const m of node.members)
    if (at.start >= m.start && at.end <= m.end) return true;
  return false;
}
