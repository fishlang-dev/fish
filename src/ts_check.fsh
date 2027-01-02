import { existsSync, readFileSync, statSync } from "std:fs";
import { basename, dirname, join, relative, resolve, sep } from "std:path";
import { CompileError, formatError, locate } from "./diag.fsh";
import type { Ids } from "./ids.fsh";
import {
  parseRecovering,
  type ClassMember,
  type Expr,
  type ObjectProp,
  type Param,
  type Pattern,
  type PropertyName,
  type Stmt,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { sources } from "./sources.fsh";
import {
  aliasOf,
  findTsConfig,
  readTsConfig,
  type TsConfig,
} from "./tsconfig.fsh";

// Standalone TypeScript type checker (`fishc check --ts` and automatic `.ts`/`.tsx` or
// `tsconfig.json` detection). Checks plain TypeScript projects with TypeScript semantics
// (`any`, truthiness with control-flow narrowing, interface and namespace declaration merging,
// structural typing, generics, utility types, strictNullChecks, noImplicitAny) without
// ownership/move errors or binary emission.

export type TsCheckDiagnostic = {
  code: string;
  file: string;
  message: string;
  start: usize;
  end: usize;
};

export type TsCheckOptions = {
  strict: boolean;
  noImplicitAny: boolean;
  strictNullChecks: boolean;
  baseUrl?: string;
  paths?: { [pattern: string]: string[] };
  pathsBase?: string;
  configPath?: string;
};

export type TsCheckFileReport = {
  file: string;
  src: string;
  diagnostics: TsCheckDiagnostic[];
};

export type TsCheckResult = {
  configPath?: string;
  files: TsCheckFileReport[];
  diagnostics: TsCheckDiagnostic[];
  problems: string[];
};

export function defaultTsCheckOptions(): TsCheckOptions {
  return {
    strict: true,
    noImplicitAny: false,
    strictNullChecks: true,
  };
}

// ============================================================================
// Type Arena
// ============================================================================

type Ty = usize;

const TY_ANY: Ty = 0;
const TY_UNKNOWN: Ty = 1;
const TY_NEVER: Ty = 2;
const TY_VOID: Ty = 3;
const TY_UNDEFINED: Ty = 4;
const TY_NULL: Ty = 5;
const TY_BOOLEAN: Ty = 6;
const TY_NUMBER: Ty = 7;
const TY_STRING: Ty = 8;
const TY_BIGINT: Ty = 9;
const TY_SYMBOL: Ty = 10;
const TY_OBJECT_PRIM: Ty = 11;

type TsProp = {
  name: string;
  type: Ty;
  optional: boolean;
  readonly: boolean;
};

type TsParamDef = {
  name: string;
  type: Ty;
  optional: boolean;
  rest: boolean;
};

type TsTypeParamDef = {
  name: string;
  constraint?: Ty;
  defaultTy?: Ty;
};

type TsSig = {
  typeParams: TsTypeParamDef[];
  params: TsParamDef[];
  ret: Ty;
};

type TsTupleElem = {
  type: Ty;
  optional: boolean;
  rest: boolean;
  name?: string;
};

type TsTypeDesc =
  | { kind: "prim"; name: string }
  | { kind: "litStr"; value: string }
  | { kind: "litNum"; value: f64; raw: string }
  | { kind: "litBool"; value: boolean }
  | { kind: "array"; elem: Ty; readonly: boolean }
  | { kind: "tuple"; elems: TsTupleElem[]; readonly: boolean }
  | {
      kind: "object";
      name?: string;
      props: TsProp[];
      indexKey?: Ty;
      indexVal?: Ty;
      indexReadonly: boolean;
      callSigs: TsSig[];
      constructSigs: TsSig[];
      fresh: boolean;
    }
  | { kind: "func"; sig: TsSig }
  | { kind: "union"; members: Ty[] }
  | { kind: "intersection"; members: Ty[] }
  | { kind: "typeParam"; name: string; constraint?: Ty }
  | { kind: "enum"; name: string; members: Map<string, Ty>; isNumeric: boolean }
  | { kind: "promise"; inner: Ty }
  | { kind: "map"; key: Ty; val: Ty }
  | { kind: "set"; elem: Ty };

type TypeArena = {
  nodes: TsTypeDesc[];
};

function newArena(): TypeArena {
  return {
    nodes: [
      { kind: "prim", name: "any" },
      { kind: "prim", name: "unknown" },
      { kind: "prim", name: "never" },
      { kind: "prim", name: "void" },
      { kind: "prim", name: "undefined" },
      { kind: "prim", name: "null" },
      { kind: "prim", name: "boolean" },
      { kind: "prim", name: "number" },
      { kind: "prim", name: "string" },
      { kind: "prim", name: "bigint" },
      { kind: "prim", name: "symbol" },
      { kind: "prim", name: "object" },
    ],
  };
}

function allocTy(arena: Mut<TypeArena>, desc: TsTypeDesc): Ty {
  const id = arena.nodes.length;
  arena.nodes.push(desc);
  return id;
}

function mkLitStr(arena: Mut<TypeArena>, value: string): Ty {
  return allocTy(arena, { kind: "litStr", value });
}

function mkLitNum(arena: Mut<TypeArena>, value: f64, raw: string): Ty {
  return allocTy(arena, { kind: "litNum", value, raw });
}

function mkLitBool(arena: Mut<TypeArena>, value: boolean): Ty {
  return allocTy(arena, { kind: "litBool", value });
}

function mkArray(
  arena: Mut<TypeArena>,
  elem: Ty,
  readonly: boolean = false,
): Ty {
  return allocTy(arena, { kind: "array", elem, readonly });
}

function mkTuple(
  arena: Mut<TypeArena>,
  elems: TsTupleElem[],
  readonly: boolean = false,
): Ty {
  return allocTy(arena, { kind: "tuple", elems, readonly });
}

function mkFunc(arena: Mut<TypeArena>, sig: TsSig): Ty {
  return allocTy(arena, { kind: "func", sig });
}

function mkObject(
  arena: Mut<TypeArena>,
  props: TsProp[],
  name?: string,
  indexKey?: Ty,
  indexVal?: Ty,
  indexReadonly: boolean = false,
  callSigs: TsSig[] = [],
  constructSigs: TsSig[] = [],
  fresh: boolean = false,
): Ty {
  return allocTy(arena, {
    kind: "object",
    name,
    props,
    indexKey,
    indexVal,
    indexReadonly,
    callSigs,
    constructSigs,
    fresh,
  });
}

function cloneProp(p: Ref<TsProp>): TsProp {
  return {
    name: p.name,
    type: p.type,
    optional: p.optional,
    readonly: p.readonly,
  };
}

function cloneParamDef(p: Ref<TsParamDef>): TsParamDef {
  return {
    name: p.name,
    type: p.type,
    optional: p.optional,
    rest: p.rest,
  };
}

function cloneTypeParamDef(tp: Ref<TsTypeParamDef>): TsTypeParamDef {
  return {
    name: tp.name,
    constraint: tp.constraint,
    defaultTy: tp.defaultTy,
  };
}

function cloneSig(s: Ref<TsSig>): TsSig {
  let tps: TsTypeParamDef[] = [];
  for (const tp of s.typeParams) tps.push(cloneTypeParamDef(tp));
  let ps: TsParamDef[] = [];
  for (const p of s.params) ps.push(cloneParamDef(p));
  return { typeParams: tps, params: ps, ret: s.ret };
}

function cloneTupleElem(e: Ref<TsTupleElem>): TsTupleElem {
  return {
    type: e.type,
    optional: e.optional,
    rest: e.rest,
    name: e.name,
  };
}

function cloneTypeDesc(d: Ref<TsTypeDesc>): TsTypeDesc {
  switch (d.kind) {
    case "prim":
      return { kind: "prim", name: d.name };
    case "litStr":
      return { kind: "litStr", value: d.value };
    case "litNum":
      return { kind: "litNum", value: d.value, raw: d.raw };
    case "litBool":
      return { kind: "litBool", value: d.value };
    case "array":
      return { kind: "array", elem: d.elem, readonly: d.readonly };
    case "tuple": {
      let elems: TsTupleElem[] = [];
      for (const e of d.elems) elems.push(cloneTupleElem(e));
      return { kind: "tuple", elems, readonly: d.readonly };
    }
    case "object": {
      let props: TsProp[] = [];
      for (const p of d.props) props.push(cloneProp(p));
      let calls: TsSig[] = [];
      for (const s of d.callSigs) calls.push(cloneSig(s));
      let ctors: TsSig[] = [];
      for (const s of d.constructSigs) ctors.push(cloneSig(s));
      return {
        kind: "object",
        name: d.name,
        props,
        indexKey: d.indexKey,
        indexVal: d.indexVal,
        indexReadonly: d.indexReadonly,
        callSigs: calls,
        constructSigs: ctors,
        fresh: d.fresh,
      };
    }
    case "func":
      return { kind: "func", sig: cloneSig(d.sig) };
    case "union": {
      let ms: Ty[] = [];
      for (const m of d.members) ms.push(m);
      return { kind: "union", members: ms };
    }
    case "intersection": {
      let ms: Ty[] = [];
      for (const m of d.members) ms.push(m);
      return { kind: "intersection", members: ms };
    }
    case "typeParam":
      return { kind: "typeParam", name: d.name, constraint: d.constraint };
    case "enum": {
      let members = new Map<string, Ty>();
      for (const [k, v] of d.members) members.set(k, v);
      return {
        kind: "enum",
        name: d.name,
        members,
        isNumeric: d.isNumeric,
      };
    }
    case "promise":
      return { kind: "promise", inner: d.inner };
    case "map":
      return { kind: "map", key: d.key, val: d.val };
    case "set":
      return { kind: "set", elem: d.elem };
  }
}

function cloneUnfresh(arena: Mut<TypeArena>, ty: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "object" || !n.fresh) return ty;
  let props: TsProp[] = [];
  for (const p of n.props) props.push(cloneProp(p));
  let calls: TsSig[] = [];
  for (const c of n.callSigs) calls.push(cloneSig(c));
  let ctors: TsSig[] = [];
  for (const c of n.constructSigs) ctors.push(cloneSig(c));
  const name = n.name;
  const ik = n.indexKey;
  const iv = n.indexVal;
  const ir = n.indexReadonly;
  return mkObject(arena, props, name, ik, iv, ir, calls, ctors, false);
}

function widenLiteral(arena: Ref<TypeArena>, ty: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "litStr") return TY_STRING;
  if (n.kind === "litNum") return TY_NUMBER;
  if (n.kind === "litBool") return TY_BOOLEAN;
  return ty;
}

function sameTypeShallow(arena: Ref<TypeArena>, a: Ty, b: Ty): boolean {
  if (a === b) return true;
  const na: Ref<TsTypeDesc> = arena.nodes[a];
  const nb: Ref<TsTypeDesc> = arena.nodes[b];
  if (na.kind === "litStr" && nb.kind === "litStr") return na.value === nb.value;
  if (na.kind === "litNum" && nb.kind === "litNum") return na.value === nb.value;
  if (na.kind === "litBool" && nb.kind === "litBool")
    return na.value === nb.value;
  return false;
}

function makeUnion(arena: Mut<TypeArena>, rawMembers: Ref<Ty[]>): Ty {
  let flat: Ty[] = [];
  for (const m of rawMembers) {
    if (m === TY_NEVER) continue;
    if (m === TY_ANY) return TY_ANY;
    const nm: Ref<TsTypeDesc> = arena.nodes[m];
    if (nm.kind === "union") {
      let sub: Ty[] = [];
      for (const s of nm.members) sub.push(s);
      for (const s of sub) {
        if (s === TY_NEVER) continue;
        if (s === TY_ANY) return TY_ANY;
        let dup = false;
        for (const ex of flat) {
          if (sameTypeShallow(arena, ex, s)) {
            dup = true;
            break;
          }
        }
        if (!dup) flat.push(s);
      }
    } else {
      let dup = false;
      for (const ex of flat) {
        if (sameTypeShallow(arena, ex, m)) {
          dup = true;
          break;
        }
      }
      if (!dup) flat.push(m);
    }
  }
  if (flat.length === 0) return TY_NEVER;
  if (flat.length === 1) return flat[0];
  // Collapse true | false -> boolean
  let hasTrue = false;
  let hasFalse = false;
  for (const m of flat) {
    const nm: Ref<TsTypeDesc> = arena.nodes[m];
    if (nm.kind === "litBool" && nm.value) hasTrue = true;
    if (nm.kind === "litBool" && !nm.value) hasFalse = true;
  }
  if (hasTrue && hasFalse) {
    let reduced: Ty[] = [];
    let addedBool = false;
    for (const m of flat) {
      const nm: Ref<TsTypeDesc> = arena.nodes[m];
      if (nm.kind === "litBool" || m === TY_BOOLEAN) {
        if (!addedBool) {
          reduced.push(TY_BOOLEAN);
          addedBool = true;
        }
      } else {
        reduced.push(m);
      }
    }
    if (reduced.length === 1) return reduced[0];
    return allocTy(arena, { kind: "union", members: reduced });
  }
  return allocTy(arena, { kind: "union", members: flat });
}

function makeIntersection(arena: Mut<TypeArena>, rawMembers: Ref<Ty[]>): Ty {
  let flat: Ty[] = [];
  for (const m of rawMembers) {
    if (m === TY_NEVER) return TY_NEVER;
    if (m === TY_ANY) return TY_ANY;
    if (m === TY_UNKNOWN) continue;
    const nm: Ref<TsTypeDesc> = arena.nodes[m];
    if (nm.kind === "intersection") {
      let sub: Ty[] = [];
      for (const s of nm.members) sub.push(s);
      for (const s of sub) flat.push(s);
    } else {
      flat.push(m);
    }
  }
  if (flat.length === 0) return TY_UNKNOWN;
  if (flat.length === 1) return flat[0];
  // If all members are object types, merge their properties into a single structural object.
  let allObjects = true;
  for (const m of flat) {
    if (arena.nodes[m].kind !== "object") {
      allObjects = false;
      break;
    }
  }
  if (allObjects) {
    let propsMap = new Map<string, TsProp>();
    let propOrder: string[] = [];
    let indexKey: Ty | undefined = undefined;
    let indexVal: Ty | undefined = undefined;
    let indexReadonly = false;
    let callSigs: TsSig[] = [];
    let constructSigs: TsSig[] = [];
    for (const m of flat) {
      const nm = cloneTypeDesc(arena.nodes[m]);
      if (nm.kind !== "object") continue;
      for (const p of nm.props) {
        const existing = propsMap.get(p.name);
        if (existing === undefined) {
          propOrder.push(p.name);
          propsMap.set(p.name, cloneProp(p));
        } else {
          const mergedType =
            existing.type === p.type
              ? existing.type
              : makeIntersection(arena, [existing.type, p.type]);
          propsMap.set(p.name, {
            name: p.name,
            type: mergedType,
            optional: existing.optional && p.optional,
            readonly: existing.readonly || p.readonly,
          });
        }
      }
      if (nm.indexKey !== undefined && nm.indexVal !== undefined) {
        indexKey = nm.indexKey;
        indexVal = nm.indexVal;
        indexReadonly = indexReadonly || nm.indexReadonly;
      }
      for (const c of nm.callSigs) callSigs.push(cloneSig(c));
      for (const c of nm.constructSigs) constructSigs.push(cloneSig(c));
    }
    let props: TsProp[] = [];
    for (const k of propOrder) {
      const p = propsMap.get(k);
      if (p !== undefined) props.push(cloneProp(p));
    }
    return mkObject(
      arena,
      props,
      undefined,
      indexKey,
      indexVal,
      indexReadonly,
      callSigs,
      constructSigs,
      false,
    );
  }
  return allocTy(arena, { kind: "intersection", members: flat });
}

function typeToString(
  arena: Ref<TypeArena>,
  ty: Ty,
  depth: usize = 0,
): string {
  if (depth > 8) return "...";
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  switch (n.kind) {
    case "prim":
      return n.name;
    case "litStr":
      return JSON.stringify(n.value);
    case "litNum":
      return n.raw;
    case "litBool":
      return n.value ? "true" : "false";
    case "array": {
      const inner = typeToString(arena, n.elem, depth + 1);
      const wrap =
        arena.nodes[n.elem].kind === "union" ||
        arena.nodes[n.elem].kind === "intersection" ||
        arena.nodes[n.elem].kind === "func"
          ? `(${inner})`
          : inner;
      return n.readonly ? `readonly ${wrap}[]` : `${wrap}[]`;
    }
    case "tuple": {
      let parts: string[] = [];
      for (const e of n.elems) {
        const prefix = e.rest ? "..." : "";
        const suffix = e.optional ? "?" : "";
        parts.push(`${prefix}${typeToString(arena, e.type, depth + 1)}${suffix}`);
      }
      return `${n.readonly ? "readonly " : ""}[${parts.join(", ")}]`;
    }
    case "object": {
      if (n.name !== undefined) return n.name!;
      let parts: string[] = [];
      for (const p of n.props) {
        const ro = p.readonly ? "readonly " : "";
        const opt = p.optional ? "?" : "";
        parts.push(
          `${ro}${p.name}${opt}: ${typeToString(arena, p.type, depth + 1)}`,
        );
      }
      if (n.indexKey !== undefined && n.indexVal !== undefined) {
        const ro = n.indexReadonly ? "readonly " : "";
        parts.push(
          `${ro}[key: ${typeToString(arena, n.indexKey!, depth + 1)}]: ${typeToString(arena, n.indexVal!, depth + 1)}`,
        );
      }
      if (parts.length === 0) return "{}";
      return `{ ${parts.join("; ")} }`;
    }
    case "func": {
      let ps: string[] = [];
      for (const p of n.sig.params) {
        const rest = p.rest ? "..." : "";
        const opt = p.optional ? "?" : "";
        ps.push(
          `${rest}${p.name}${opt}: ${typeToString(arena, p.type, depth + 1)}`,
        );
      }
      return `(${ps.join(", ")}) => ${typeToString(arena, n.sig.ret, depth + 1)}`;
    }
    case "union": {
      let parts: string[] = [];
      for (const m of n.members)
        parts.push(typeToString(arena, m, depth + 1));
      return parts.join(" | ");
    }
    case "intersection": {
      let parts: string[] = [];
      for (const m of n.members)
        parts.push(typeToString(arena, m, depth + 1));
      return parts.join(" & ");
    }
    case "typeParam":
      return n.name;
    case "enum":
      return n.name;
    case "promise":
      return `Promise<${typeToString(arena, n.inner, depth + 1)}>`;
    case "map":
      return `Map<${typeToString(arena, n.key, depth + 1)}, ${typeToString(arena, n.val, depth + 1)}>`;
    case "set":
      return `Set<${typeToString(arena, n.elem, depth + 1)}>`;
  }
}

// ============================================================================
// Structural Assignability
// ============================================================================

function isAssignable(
  arena: Ref<TypeArena>,
  src: Ty,
  dst: Ty,
  strictNullChecks: boolean,
  seen: Mut<Set<string>>,
): boolean {
  if (src === dst) return true;
  if (src === TY_NEVER) return true;
  if (dst === TY_ANY || dst === TY_UNKNOWN) return true;
  if (src === TY_ANY) return dst !== TY_NEVER;
  if (dst === TY_NEVER) return false;
  if (!strictNullChecks && (src === TY_NULL || src === TY_UNDEFINED)) {
    return true;
  }
  if (dst === TY_VOID && src === TY_UNDEFINED) return true;

  const key = `${src}:${dst}`;
  if (seen.has(key)) return true;
  seen.add(key);
  const res = isAssignableInner(arena, src, dst, strictNullChecks, seen);
  seen.delete(key);
  return res;
}

function isAssignableInner(
  arena: Ref<TypeArena>,
  src: Ty,
  dst: Ty,
  strictNullChecks: boolean,
  seen: Mut<Set<string>>,
): boolean {
  const sn: Ref<TsTypeDesc> = arena.nodes[src];
  const dn: Ref<TsTypeDesc> = arena.nodes[dst];

  // Union on source: every member must be assignable to dst
  if (sn.kind === "union") {
    for (const m of sn.members) {
      if (!isAssignable(arena, m, dst, strictNullChecks, seen)) return false;
    }
    return true;
  }

  // Union on target: source must be assignable to at least one member
  if (dn.kind === "union") {
    for (const m of dn.members) {
      if (isAssignable(arena, src, m, strictNullChecks, seen)) return true;
    }
    return false;
  }

  // Intersection on target: source must be assignable to every member
  if (dn.kind === "intersection") {
    for (const m of dn.members) {
      if (!isAssignable(arena, src, m, strictNullChecks, seen)) return false;
    }
    return true;
  }

  // Intersection on source: any member assignable to target
  if (sn.kind === "intersection") {
    for (const m of sn.members) {
      if (isAssignable(arena, m, dst, strictNullChecks, seen)) return true;
    }
    return false;
  }

  // Type parameter
  if (sn.kind === "typeParam") {
    if (dn.kind === "typeParam" && sn.name === dn.name) return true;
    if (sn.constraint !== undefined) {
      return isAssignable(arena, sn.constraint!, dst, strictNullChecks, seen);
    }
    return false;
  }
  if (dn.kind === "typeParam") {
    return false;
  }

  // Empty object `{}` accepts any non-nullish, non-unknown, non-void value
  if (
    dn.kind === "object" &&
    dn.props.length === 0 &&
    dn.indexVal === undefined &&
    dn.callSigs.length === 0 &&
    dn.constructSigs.length === 0
  ) {
    if (!strictNullChecks) return src !== TY_UNKNOWN && src !== TY_VOID;
    return (
      src !== TY_NULL &&
      src !== TY_UNDEFINED &&
      src !== TY_UNKNOWN &&
      src !== TY_VOID
    );
  }

  // Literals -> primitives and literal equality
  if (sn.kind === "litStr") {
    if (dst === TY_STRING) return true;
    if (dn.kind === "litStr") return sn.value === dn.value;
    if (dn.kind === "enum") {
      for (const [, mv] of dn.members) {
        if (isAssignable(arena, src, mv, strictNullChecks, seen)) return true;
      }
      return false;
    }
    return false;
  }
  if (sn.kind === "litNum") {
    if (dst === TY_NUMBER) return true;
    if (dn.kind === "litNum") return sn.value === dn.value;
    if (dn.kind === "enum" && dn.isNumeric) return true;
    return false;
  }
  if (sn.kind === "litBool") {
    if (dst === TY_BOOLEAN) return true;
    if (dn.kind === "litBool") return sn.value === dn.value;
    return false;
  }

  // Enum assignability
  if (sn.kind === "enum") {
    if (dn.kind === "enum") return sn.name === dn.name;
    if (sn.isNumeric && dst === TY_NUMBER) return true;
    if (!sn.isNumeric && dst === TY_STRING) return true;
    return false;
  }
  if (dn.kind === "enum") {
    if (dn.isNumeric && src === TY_NUMBER) return true;
    return false;
  }

  // Non-primitive `object` type
  if (dst === TY_OBJECT_PRIM) {
    return (
      sn.kind === "object" ||
      sn.kind === "array" ||
      sn.kind === "tuple" ||
      sn.kind === "func" ||
      sn.kind === "promise" ||
      sn.kind === "map" ||
      sn.kind === "set" ||
      src === TY_OBJECT_PRIM
    );
  }

  // Arrays
  if (sn.kind === "array" && dn.kind === "array") {
    if (sn.readonly && !dn.readonly) return false;
    return isAssignable(arena, sn.elem, dn.elem, strictNullChecks, seen);
  }

  // Tuples
  if (sn.kind === "tuple" && dn.kind === "tuple") {
    if (sn.readonly && !dn.readonly) return false;
    let minDst: usize = 0;
    for (const e of dn.elems) {
      if (!e.optional && !e.rest) minDst++;
    }
    if (sn.elems.length < minDst) return false;
    const hasDstRest =
      dn.elems.length > 0 && dn.elems[dn.elems.length - 1].rest;
    if (!hasDstRest && sn.elems.length > dn.elems.length) return false;
    for (let i: usize = 0; i < sn.elems.length; i++) {
      const se: Ref<TsTupleElem> = sn.elems[i];
      const di = i < dn.elems.length ? i : dn.elems.length - 1;
      const de: Ref<TsTupleElem> = dn.elems[di];
      const targetTy = de.rest ? arrayElemOf(arena, de.type) : de.type;
      const srcTy = se.rest ? arrayElemOf(arena, se.type) : se.type;
      if (!isAssignable(arena, srcTy, targetTy, strictNullChecks, seen))
        return false;
    }
    return true;
  }

  // Tuple -> Array
  if (sn.kind === "tuple" && dn.kind === "array") {
    if (sn.readonly && !dn.readonly) return false;
    for (const se of sn.elems) {
      const srcTy = se.rest ? arrayElemOf(arena, se.type) : se.type;
      if (!isAssignable(arena, srcTy, dn.elem, strictNullChecks, seen))
        return false;
    }
    return true;
  }

  // Promise / Map / Set
  if (sn.kind === "promise" && dn.kind === "promise") {
    return isAssignable(arena, sn.inner, dn.inner, strictNullChecks, seen);
  }
  if (sn.kind === "map" && dn.kind === "map") {
    return (
      isAssignable(arena, sn.key, dn.key, strictNullChecks, seen) &&
      isAssignable(arena, sn.val, dn.val, strictNullChecks, seen)
    );
  }
  if (sn.kind === "set" && dn.kind === "set") {
    return isAssignable(arena, sn.elem, dn.elem, strictNullChecks, seen);
  }

  // Functions
  if (sn.kind === "func" && dn.kind === "func") {
    return sigAssignable(arena, sn.sig, dn.sig, strictNullChecks, seen);
  }

  // Objects (structural)
  if (sn.kind === "object" && dn.kind === "object") {
    // Check all target properties
    for (const dp of dn.props) {
      const sp = findProp(sn.props, dp.name);
      if (sp === undefined) {
        if (dp.optional) continue;
        // Check if source has an index signature covering this property
        if (sn.indexVal !== undefined) {
          if (
            !isAssignable(
              arena,
              sn.indexVal!,
              dp.type,
              strictNullChecks,
              seen,
            )
          ) {
            return false;
          }
          continue;
        }
        return false;
      }
      if (sp!.optional && !dp.optional) {
        if (strictNullChecks) return false;
      }
      if (
        !isAssignable(arena, sp!.type, dp.type, strictNullChecks, seen)
      ) {
        return false;
      }
    }
    // Check target index signature
    if (dn.indexVal !== undefined) {
      for (const sp of sn.props) {
        if (
          !isAssignable(arena, sp.type, dn.indexVal!, strictNullChecks, seen)
        ) {
          return false;
        }
      }
      if (sn.indexVal !== undefined) {
        if (
          !isAssignable(
            arena,
            sn.indexVal!,
            dn.indexVal!,
            strictNullChecks,
            seen,
          )
        ) {
          return false;
        }
      }
    }
    return true;
  }

  return false;
}

function sigAssignable(
  arena: Ref<TypeArena>,
  src: Ref<TsSig>,
  dst: Ref<TsSig>,
  strictNullChecks: boolean,
  seen: Mut<Set<string>>,
): boolean {
  // Return type: void target accepts any return type in TS
  if (dst.ret !== TY_VOID) {
    if (!isAssignable(arena, src.ret, dst.ret, strictNullChecks, seen)) {
      return false;
    }
  }
  // Source may have fewer required params than target
  let srcReq: usize = 0;
  for (const p of src.params) {
    if (!p.optional && !p.rest) srcReq++;
  }
  let dstMax: usize = dst.params.length;
  const dstHasRest =
    dst.params.length > 0 && dst.params[dst.params.length - 1].rest;
  if (!dstHasRest && srcReq > dstMax) return false;
  const n = src.params.length < dst.params.length ? src.params.length : dst.params.length;
  for (let i: usize = 0; i < n; i++) {
    const sp: Ref<TsParamDef> = src.params[i];
    const dp: Ref<TsParamDef> = dst.params[i];
    // Contravariant (or bivariant for method compatibility): dst param assignable to src param
    if (
      !isAssignable(arena, dp.type, sp.type, strictNullChecks, seen) &&
      !isAssignable(arena, sp.type, dp.type, strictNullChecks, seen)
    ) {
      return false;
    }
  }
  return true;
}

function findProp(props: Ref<TsProp[]>, name: string): TsProp | undefined {
  for (const p of props) {
    if (p.name === name) return cloneProp(p);
  }
  return undefined;
}

function arrayElemOf(arena: Ref<TypeArena>, ty: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "array") return n.elem;
  return TY_ANY;
}

function containsNullish(arena: Ref<TypeArena>, ty: Ty): {
  hasNull: boolean;
  hasUndefined: boolean;
} {
  if (ty === TY_NULL) return { hasNull: true, hasUndefined: false };
  if (ty === TY_UNDEFINED) return { hasNull: false, hasUndefined: true };
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "union") {
    let hasNull = false;
    let hasUndefined = false;
    for (const m of n.members) {
      if (m === TY_NULL) hasNull = true;
      if (m === TY_UNDEFINED) hasUndefined = true;
    }
    return { hasNull, hasUndefined };
  }
  return { hasNull: false, hasUndefined: false };
}

function stripNullish(
  arena: Mut<TypeArena>,
  ty: Ty,
  dropNull: boolean = true,
  dropUndefined: boolean = true,
): Ty {
  if (dropNull && ty === TY_NULL) return TY_NEVER;
  if (dropUndefined && ty === TY_UNDEFINED) return TY_NEVER;
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    if (dropNull && m === TY_NULL) continue;
    if (dropUndefined && m === TY_UNDEFINED) continue;
    kept.push(m);
  }
  return makeUnion(arena, kept);
}

function narrowTruthy(arena: Mut<TypeArena>, ty: Ty): Ty {
  if (ty === TY_NULL || ty === TY_UNDEFINED) return TY_NEVER;
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "litBool" && !n.value) return TY_NEVER;
  if (n.kind === "litStr" && n.value === "") return TY_NEVER;
  if (n.kind === "litNum" && n.value === 0.0) return TY_NEVER;
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    if (m === TY_NULL || m === TY_UNDEFINED) continue;
    const mn: Ref<TsTypeDesc> = arena.nodes[m];
    if (mn.kind === "litBool" && !mn.value) continue;
    if (mn.kind === "litStr" && mn.value === "") continue;
    if (mn.kind === "litNum" && mn.value === 0.0) continue;
    kept.push(m);
  }
  return makeUnion(arena, kept);
}

function narrowFalsy(arena: Mut<TypeArena>, ty: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    if (
      m === TY_NULL ||
      m === TY_UNDEFINED ||
      m === TY_STRING ||
      m === TY_NUMBER ||
      m === TY_BOOLEAN ||
      m === TY_BIGINT ||
      m === TY_ANY ||
      m === TY_UNKNOWN
    ) {
      kept.push(m);
      continue;
    }
    const mn: Ref<TsTypeDesc> = arena.nodes[m];
    if (
      (mn.kind === "litBool" && !mn.value) ||
      (mn.kind === "litStr" && mn.value === "") ||
      (mn.kind === "litNum" && mn.value === 0.0)
    ) {
      kept.push(m);
    }
  }
  return kept.length === 0 ? TY_NEVER : makeUnion(arena, kept);
}

function matchesTypeof(
  arena: Ref<TypeArena>,
  ty: Ty,
  tag: string,
): "yes" | "no" | "maybe" {
  if (ty === TY_ANY || ty === TY_UNKNOWN) return "maybe";
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (tag === "string") {
    if (ty === TY_STRING || n.kind === "litStr") return "yes";
    if (n.kind === "enum" && !n.isNumeric) return "yes";
    return "no";
  }
  if (tag === "number") {
    if (ty === TY_NUMBER || n.kind === "litNum") return "yes";
    if (n.kind === "enum" && n.isNumeric) return "yes";
    return "no";
  }
  if (tag === "boolean") {
    if (ty === TY_BOOLEAN || n.kind === "litBool") return "yes";
    return "no";
  }
  if (tag === "bigint") return ty === TY_BIGINT ? "yes" : "no";
  if (tag === "symbol") return ty === TY_SYMBOL ? "yes" : "no";
  if (tag === "undefined") return ty === TY_UNDEFINED ? "yes" : "no";
  if (tag === "function") return n.kind === "func" ? "yes" : "no";
  if (tag === "object") {
    if (
      ty === TY_NULL ||
      ty === TY_OBJECT_PRIM ||
      n.kind === "object" ||
      n.kind === "array" ||
      n.kind === "tuple" ||
      n.kind === "promise" ||
      n.kind === "map" ||
      n.kind === "set"
    )
      return "yes";
    return "no";
  }
  return "maybe";
}

function typeofPrim(tag: string): Ty {
  if (tag === "string") return TY_STRING;
  if (tag === "number") return TY_NUMBER;
  if (tag === "boolean") return TY_BOOLEAN;
  if (tag === "bigint") return TY_BIGINT;
  if (tag === "symbol") return TY_SYMBOL;
  if (tag === "undefined") return TY_UNDEFINED;
  if (tag === "object") return TY_OBJECT_PRIM;
  return TY_ANY;
}

function narrowTypeof(
  arena: Mut<TypeArena>,
  ty: Ty,
  tag: string,
  positive: boolean,
): Ty {
  if (ty === TY_ANY) return positive ? typeofPrim(tag) : TY_ANY;
  if (ty === TY_UNKNOWN) return positive ? typeofPrim(tag) : TY_UNKNOWN;
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "union") {
    let kept: Ty[] = [];
    for (const m of n.members) {
      const hit = matchesTypeof(arena, m, tag);
      if (positive) {
        if (hit === "yes" || hit === "maybe") kept.push(m);
      } else {
        if (hit === "no" || hit === "maybe") kept.push(m);
      }
    }
    if (kept.length === 0 && positive) return typeofPrim(tag);
    return makeUnion(arena, kept);
  }
  const hit = matchesTypeof(arena, ty, tag);
  if (positive) {
    return hit === "no" ? TY_NEVER : ty;
  }
  return hit === "yes" ? TY_NEVER : ty;
}

function narrowByIn(
  arena: Mut<TypeArena>,
  ty: Ty,
  propName: string,
  positive: boolean,
): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    const mn: Ref<TsTypeDesc> = arena.nodes[m];
    if (mn.kind === "object") {
      const p = findProp(mn.props, propName);
      if (positive) {
        if (p !== undefined || mn.indexVal !== undefined) kept.push(m);
      } else {
        if (p === undefined || p!.optional) kept.push(m);
      }
    } else if (!positive) {
      kept.push(m);
    }
  }
  return kept.length === 0 ? ty : makeUnion(arena, kept);
}

function narrowByDiscriminant(
  arena: Mut<TypeArena>,
  ty: Ty,
  propName: string,
  litTy: Ty,
  positive: boolean,
  strictNullChecks: boolean,
): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    const mn: Ref<TsTypeDesc> = arena.nodes[m];
    if (mn.kind === "object") {
      const p = findProp(mn.props, propName);
      if (p !== undefined) {
        let seen = new Set<string>();
        const canMatch = isAssignable(
          arena,
          litTy,
          p!.type,
          strictNullChecks,
          seen,
        );
        let seen2 = new Set<string>();
        const exactMatch =
          canMatch &&
          isAssignable(arena, p!.type, litTy, strictNullChecks, seen2);
        if (positive) {
          if (canMatch) kept.push(m);
        } else {
          if (!exactMatch) kept.push(m);
        }
        continue;
      }
    }
    if (!positive) kept.push(m);
  }
  return kept.length === 0 ? ty : makeUnion(arena, kept);
}

function narrowByArray(
  arena: Mut<TypeArena>,
  ty: Ty,
  positive: boolean,
): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "union") {
    let kept: Ty[] = [];
    for (const m of n.members) {
      const mn: Ref<TsTypeDesc> = arena.nodes[m];
      const isArr = mn.kind === "array" || mn.kind === "tuple";
      if (positive ? isArr : !isArr) kept.push(m);
    }
    return kept.length === 0 ? (positive ? mkArray(arena, TY_ANY) : ty) : makeUnion(arena, kept);
  }
  if (positive && (ty === TY_UNKNOWN || ty === TY_ANY)) {
    return mkArray(arena, TY_ANY);
  }
  return ty;
}

// ============================================================================
// Type Transformations (keyof, indexed access, utility types, instantiation)
// ============================================================================

function evalKeyof(arena: Mut<TypeArena>, ty: Ty): Ty {
  if (ty === TY_ANY) return makeUnion(arena, [TY_STRING, TY_NUMBER, TY_SYMBOL]);
  const n = cloneTypeDesc(arena.nodes[ty]);
  if (n.kind === "object") {
    let keys: Ty[] = [];
    for (const p of n.props) keys.push(mkLitStr(arena, p.name));
    if (n.indexKey !== undefined) keys.push(n.indexKey!);
    return keys.length === 0 ? TY_NEVER : makeUnion(arena, keys);
  }
  if (n.kind === "union") {
    if (n.members.length === 0) return TY_NEVER;
    let parts: Ty[] = [];
    for (const m of n.members) parts.push(evalKeyof(arena, m));
    return makeIntersection(arena, parts);
  }
  return TY_STRING;
}

function extractLiteralStrings(arena: Ref<TypeArena>, ty: Ty): string[] {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "litStr") return [n.value];
  if (n.kind === "litNum") return [n.raw];
  if (n.kind === "union") {
    let out: string[] = [];
    for (const m of n.members) {
      const sub = extractLiteralStrings(arena, m);
      for (const s of sub) out.push(s);
    }
    return out;
  }
  return [];
}

function evalIndexedAccess(
  arena: Mut<TypeArena>,
  objTy: Ty,
  idxTy: Ty,
  strictNullChecks: boolean,
): Ty {
  if (objTy === TY_ANY || idxTy === TY_ANY) return TY_ANY;
  const on = cloneTypeDesc(arena.nodes[objTy]);
  if (on.kind === "array") {
    return on.elem;
  }
  if (on.kind === "tuple") {
    const idxNode = cloneTypeDesc(arena.nodes[idxTy]);
    if (idxNode.kind === "litNum") {
      const i = idxNode.value as i64;
      if (i >= 0 && (i as usize) < on.elems.length) {
        return on.elems[i as usize].type;
      }
    }
    let elems: Ty[] = [];
    for (const e of on.elems) elems.push(e.type);
    return makeUnion(arena, elems);
  }
  if (on.kind === "object") {
    const keys = extractLiteralStrings(arena, idxTy);
    if (keys.length > 0) {
      let propTys: Ty[] = [];
      for (const k of keys) {
        const p = findProp(on.props, k);
        if (p !== undefined) {
          propTys.push(
            p!.optional && strictNullChecks
              ? makeUnion(arena, [p!.type, TY_UNDEFINED])
              : p!.type,
          );
        } else if (on.indexVal !== undefined) {
          propTys.push(on.indexVal!);
        }
      }
      if (propTys.length > 0) return makeUnion(arena, propTys);
    }
    if (on.indexVal !== undefined) return on.indexVal!;
    return TY_ANY;
  }
  if (on.kind === "union") {
    let results: Ty[] = [];
    for (const m of on.members) {
      results.push(evalIndexedAccess(arena, m, idxTy, strictNullChecks));
    }
    return makeUnion(arena, results);
  }
  return TY_ANY;
}

function evalUtilityType(
  arena: Mut<TypeArena>,
  name: string,
  args: Ref<Ty[]>,
  strictNullChecks: boolean,
): Ty | undefined {
  if (name === "Array" || name === "ReadonlyArray") {
    const elem = args.length > 0 ? args[0] : TY_ANY;
    return mkArray(arena, elem, name === "ReadonlyArray");
  }
  if (name === "Promise") {
    const inner = args.length > 0 ? args[0] : TY_ANY;
    return allocTy(arena, { kind: "promise", inner });
  }
  if (name === "Map") {
    const k = args.length > 0 ? args[0] : TY_ANY;
    const v = args.length > 1 ? args[1] : TY_ANY;
    return allocTy(arena, { kind: "map", key: k, val: v });
  }
  if (name === "Set") {
    const e = args.length > 0 ? args[0] : TY_ANY;
    return allocTy(arena, { kind: "set", elem: e });
  }
  if (name === "Partial") {
    if (args.length === 0) return TY_ANY;
    const target = args[0];
    const tn: Ref<TsTypeDesc> = arena.nodes[target];
    if (tn.kind !== "object") return target;
    let props: TsProp[] = [];
    for (const p of tn.props) {
      props.push({
        name: p.name,
        type: p.type,
        optional: true,
        readonly: p.readonly,
      });
    }
    const ik = tn.indexKey;
    const iv = tn.indexVal;
    const ir = tn.indexReadonly;
    return mkObject(arena, props, undefined, ik, iv, ir);
  }
  if (name === "Required") {
    if (args.length === 0) return TY_ANY;
    const target = args[0];
    const tn: Ref<TsTypeDesc> = arena.nodes[target];
    if (tn.kind !== "object") return target;
    let rawProps: TsProp[] = [];
    for (const p of tn.props) rawProps.push(cloneProp(p));
    const ik = tn.indexKey;
    const iv = tn.indexVal;
    const ir = tn.indexReadonly;
    let props: TsProp[] = [];
    for (const p of rawProps) {
      const stripped = p.optional
        ? stripNullish(arena, p.type, false, true)
        : p.type;
      props.push({
        name: p.name,
        type: stripped === TY_NEVER ? p.type : stripped,
        optional: false,
        readonly: p.readonly,
      });
    }
    return mkObject(arena, props, undefined, ik, iv, ir);
  }
  if (name === "Readonly") {
    if (args.length === 0) return TY_ANY;
    const target = args[0];
    const tn = cloneTypeDesc(arena.nodes[target]);
    if (tn.kind === "array") {
      return mkArray(arena, tn.elem, true);
    }
    if (tn.kind === "tuple") {
      return mkTuple(arena, tn.elems, true);
    }
    if (tn.kind !== "object") return target;
    let props: TsProp[] = [];
    for (const p of tn.props) {
      props.push({
        name: p.name,
        type: p.type,
        optional: p.optional,
        readonly: true,
      });
    }
    return mkObject(arena, props, undefined, tn.indexKey, tn.indexVal, true);
  }
  if (name === "Pick") {
    if (args.length < 2) return TY_ANY;
    const target = args[0];
    const keys = new Set<string>(extractLiteralStrings(arena, args[1]));
    const tn: Ref<TsTypeDesc> = arena.nodes[target];
    if (tn.kind !== "object") return target;
    let props: TsProp[] = [];
    for (const p of tn.props) {
      if (keys.has(p.name)) props.push(cloneProp(p));
    }
    return mkObject(arena, props);
  }
  if (name === "Omit") {
    if (args.length < 2) return TY_ANY;
    const target = args[0];
    const keys = new Set<string>(extractLiteralStrings(arena, args[1]));
    const tn: Ref<TsTypeDesc> = arena.nodes[target];
    if (tn.kind !== "object") return target;
    let props: TsProp[] = [];
    for (const p of tn.props) {
      if (!keys.has(p.name)) props.push(cloneProp(p));
    }
    const ik = tn.indexKey;
    const iv = tn.indexVal;
    const ir = tn.indexReadonly;
    return mkObject(arena, props, undefined, ik, iv, ir);
  }
  if (name === "Record") {
    if (args.length < 2) return TY_ANY;
    const kTy = args[0];
    const vTy = args[1];
    const keys = extractLiteralStrings(arena, kTy);
    if (keys.length > 0 && isOnlyLiteralKeys(arena, kTy)) {
      let props: TsProp[] = [];
      for (const k of keys) {
        props.push({ name: k, type: vTy, optional: false, readonly: false });
      }
      return mkObject(arena, props);
    }
    return mkObject(arena, [], undefined, kTy, vTy, false);
  }
  if (name === "NonNullable") {
    if (args.length === 0) return TY_ANY;
    return stripNullish(arena, args[0], true, true);
  }
  if (name === "Exclude") {
    if (args.length < 2) return TY_ANY;
    const src = args[0];
    const excl = args[1];
    const sn: Ref<TsTypeDesc> = arena.nodes[src];
    if (sn.kind === "union") {
      let members: Ty[] = [];
      for (const m of sn.members) members.push(m);
      let kept: Ty[] = [];
      for (const m of members) {
        let seen = new Set<string>();
        if (!isAssignable(arena, m, excl, strictNullChecks, seen)) {
          kept.push(m);
        }
      }
      return makeUnion(arena, kept);
    }
    let seen = new Set<string>();
    return isAssignable(arena, src, excl, strictNullChecks, seen)
      ? TY_NEVER
      : src;
  }
  if (name === "Extract") {
    if (args.length < 2) return TY_ANY;
    const src = args[0];
    const keep = args[1];
    const sn: Ref<TsTypeDesc> = arena.nodes[src];
    if (sn.kind === "union") {
      let members: Ty[] = [];
      for (const m of sn.members) members.push(m);
      let kept: Ty[] = [];
      for (const m of members) {
        let seen = new Set<string>();
        if (isAssignable(arena, m, keep, strictNullChecks, seen)) {
          kept.push(m);
        }
      }
      return makeUnion(arena, kept);
    }
    let seen = new Set<string>();
    return isAssignable(arena, src, keep, strictNullChecks, seen)
      ? src
      : TY_NEVER;
  }
  if (name === "ReturnType") {
    if (args.length === 0) return TY_ANY;
    const tn: Ref<TsTypeDesc> = arena.nodes[args[0]];
    if (tn.kind === "func") return tn.sig.ret;
    return TY_ANY;
  }
  if (name === "Parameters") {
    if (args.length === 0) return TY_ANY;
    const tn: Ref<TsTypeDesc> = arena.nodes[args[0]];
    if (tn.kind === "func") {
      let elems: TsTupleElem[] = [];
      for (const p of tn.sig.params) {
        elems.push({
          type: p.type,
          optional: p.optional,
          rest: p.rest,
          name: p.name,
        });
      }
      return mkTuple(arena, elems);
    }
    return mkArray(arena, TY_ANY);
  }
  if (name === "Awaited") {
    if (args.length === 0) return TY_ANY;
    let cur = args[0];
    for (let i: usize = 0; i < 8; i++) {
      const cn: Ref<TsTypeDesc> = arena.nodes[cur];
      if (cn.kind === "promise") cur = cn.inner;
      else break;
    }
    return cur;
  }
  return undefined;
}

function isOnlyLiteralKeys(arena: Ref<TypeArena>, ty: Ty): boolean {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind === "litStr" || n.kind === "litNum") return true;
  if (n.kind === "union") {
    for (const m of n.members) {
      if (!isOnlyLiteralKeys(arena, m)) return false;
    }
    return n.members.length > 0;
  }
  return false;
}

function substituteTy(
  arena: Mut<TypeArena>,
  ty: Ty,
  subst: Ref<Map<string, Ty>>,
): Ty {
  if (subst.size === 0) return ty;
  let visited = new Map<Ty, Ty>();
  return substituteTyInner(arena, ty, subst, visited, 0);
}

function substituteTyInner(
  arena: Mut<TypeArena>,
  ty: Ty,
  subst: Ref<Map<string, Ty>>,
  visited: Mut<Map<Ty, Ty>>,
  depth: usize,
): Ty {
  if (depth > 32) return ty;
  const cached = visited.get(ty);
  if (cached !== undefined) return cached!;
  const n = cloneTypeDesc(arena.nodes[ty]);
  switch (n.kind) {
    case "prim":
    case "litStr":
    case "litNum":
    case "litBool":
    case "enum":
      return ty;
    case "typeParam": {
      const hit = subst.get(n.name);
      return hit !== undefined ? hit! : ty;
    }
    case "array": {
      const next = substituteTyInner(arena, n.elem, subst, visited, depth + 1);
      return next === n.elem ? ty : mkArray(arena, next, n.readonly);
    }
    case "tuple": {
      let next: TsTupleElem[] = [];
      for (const e of n.elems) {
        next.push({
          type: substituteTyInner(arena, e.type, subst, visited, depth + 1),
          optional: e.optional,
          rest: e.rest,
          name: e.name,
        });
      }
      return mkTuple(arena, next, n.readonly);
    }
    case "object": {
      const outId = mkObject(arena, [], n.name);
      visited.set(ty, outId);
      let props: TsProp[] = [];
      for (const p of n.props) {
        props.push({
          name: p.name,
          type: substituteTyInner(arena, p.type, subst, visited, depth + 1),
          optional: p.optional,
          readonly: p.readonly,
        });
      }
      let calls: TsSig[] = [];
      for (const c of n.callSigs)
        calls.push(substituteSigInner(arena, c, subst, visited, depth + 1));
      let ctors: TsSig[] = [];
      for (const c of n.constructSigs)
        ctors.push(substituteSigInner(arena, c, subst, visited, depth + 1));
      const nik =
        n.indexKey !== undefined
          ? substituteTyInner(arena, n.indexKey!, subst, visited, depth + 1)
          : undefined;
      const niv =
        n.indexVal !== undefined
          ? substituteTyInner(arena, n.indexVal!, subst, visited, depth + 1)
          : undefined;
      arena.nodes[outId] = {
        kind: "object",
        name: n.name,
        props,
        indexKey: nik,
        indexVal: niv,
        indexReadonly: n.indexReadonly,
        callSigs: calls,
        constructSigs: ctors,
        fresh: n.fresh,
      };
      return outId;
    }
    case "func": {
      const sig = substituteSigInner(arena, n.sig, subst, visited, depth + 1);
      return mkFunc(arena, sig);
    }
    case "union": {
      let next: Ty[] = [];
      for (const m of n.members)
        next.push(substituteTyInner(arena, m, subst, visited, depth + 1));
      return makeUnion(arena, next);
    }
    case "intersection": {
      let next: Ty[] = [];
      for (const m of n.members)
        next.push(substituteTyInner(arena, m, subst, visited, depth + 1));
      return makeIntersection(arena, next);
    }
    case "promise": {
      const next = substituteTyInner(arena, n.inner, subst, visited, depth + 1);
      return next === n.inner
        ? ty
        : allocTy(arena, { kind: "promise", inner: next });
    }
    case "map": {
      const nk = substituteTyInner(arena, n.key, subst, visited, depth + 1);
      const nv = substituteTyInner(arena, n.val, subst, visited, depth + 1);
      return nk === n.key && nv === n.val
        ? ty
        : allocTy(arena, { kind: "map", key: nk, val: nv });
    }
    case "set": {
      const ne = substituteTyInner(arena, n.elem, subst, visited, depth + 1);
      return ne === n.elem ? ty : allocTy(arena, { kind: "set", elem: ne });
    }
  }
}

function substituteSig(
  arena: Mut<TypeArena>,
  sig: Ref<TsSig>,
  subst: Ref<Map<string, Ty>>,
): TsSig {
  let visited = new Map<Ty, Ty>();
  return substituteSigInner(arena, sig, subst, visited, 0);
}

function substituteSigInner(
  arena: Mut<TypeArena>,
  sig: Ref<TsSig>,
  subst: Ref<Map<string, Ty>>,
  visited: Mut<Map<Ty, Ty>>,
  depth: usize,
): TsSig {
  let ps: TsParamDef[] = [];
  for (const p of sig.params) {
    ps.push({
      name: p.name,
      type: substituteTyInner(arena, p.type, subst, visited, depth + 1),
      optional: p.optional,
      rest: p.rest,
    });
  }
  const ret = substituteTyInner(arena, sig.ret, subst, visited, depth + 1);
  return { typeParams: [], params: ps, ret };
}

function inferTypeArgsFromPair(
  arena: Ref<TypeArena>,
  paramTy: Ty,
  argTy: Ty,
  inferred: Mut<Map<string, Ty>>,
): void {
  let seen = new Set<string>();
  inferTypeArgsFromPairInner(arena, paramTy, argTy, inferred, seen);
}

function inferTypeArgsFromPairInner(
  arena: Ref<TypeArena>,
  paramTy: Ty,
  argTy: Ty,
  inferred: Mut<Map<string, Ty>>,
  seen: Mut<Set<string>>,
): void {
  const key = `${paramTy}:${argTy}`;
  if (seen.has(key)) return;
  seen.add(key);

  const pn: Ref<TsTypeDesc> = arena.nodes[paramTy];
  if (pn.kind === "typeParam") {
    if (!inferred.has(pn.name)) {
      inferred.set(pn.name, widenLiteral(arena, argTy));
    }
    return;
  }
  const an: Ref<TsTypeDesc> = arena.nodes[argTy];
  if (pn.kind === "array" && an.kind === "array") {
    inferTypeArgsFromPairInner(arena, pn.elem, an.elem, inferred, seen);
    return;
  }
  if (pn.kind === "promise" && an.kind === "promise") {
    inferTypeArgsFromPairInner(arena, pn.inner, an.inner, inferred, seen);
    return;
  }
  if (pn.kind === "map" && an.kind === "map") {
    inferTypeArgsFromPairInner(arena, pn.key, an.key, inferred, seen);
    inferTypeArgsFromPairInner(arena, pn.val, an.val, inferred, seen);
    return;
  }
  if (pn.kind === "set" && an.kind === "set") {
    inferTypeArgsFromPairInner(arena, pn.elem, an.elem, inferred, seen);
    return;
  }
  if (pn.kind === "func" && an.kind === "func") {
    const n =
      pn.sig.params.length < an.sig.params.length
        ? pn.sig.params.length
        : an.sig.params.length;
    for (let i: usize = 0; i < n; i++) {
      inferTypeArgsFromPairInner(
        arena,
        pn.sig.params[i].type,
        an.sig.params[i].type,
        inferred,
        seen,
      );
    }
    inferTypeArgsFromPairInner(arena, pn.sig.ret, an.sig.ret, inferred, seen);
    return;
  }
  if (pn.kind === "object" && an.kind === "object") {
    for (const pp of pn.props) {
      const ap = findProp(an.props, pp.name);
      if (ap !== undefined) {
        inferTypeArgsFromPairInner(arena, pp.type, ap!.type, inferred, seen);
      }
    }
  }
}

// ============================================================================
// Scopes, Declarations, and Module Exports
// ============================================================================

type GenericTypeDecl = {
  typeParams: TsTypeParamDef[];
  body: Ty;
};

type TsNamespaceData = {
  values: Map<string, Ty>;
  types: Map<string, GenericTypeDecl>;
};

type ModuleExports = {
  values: Map<string, Ty>;
  types: Map<string, GenericTypeDecl>;
  defaultValue?: Ty;
  defaultType?: GenericTypeDecl;
  cyclic?: boolean;
};

type ScopeFrame = {
  values: Map<string, Ty>;
  constBindings: Set<string>;
  types: Map<string, GenericTypeDecl>;
  namespaces: Map<string, TsNamespaceData>;
};

function newScopeFrame(): ScopeFrame {
  return {
    values: new Map<string, Ty>(),
    constBindings: new Set<string>(),
    types: new Map<string, GenericTypeDecl>(),
    namespaces: new Map<string, TsNamespaceData>(),
  };
}

function cloneGenericDecl(d: Ref<GenericTypeDecl>): GenericTypeDecl {
  let tps: TsTypeParamDef[] = [];
  for (const tp of d.typeParams) tps.push(cloneTypeParamDef(tp));
  return { typeParams: tps, body: d.body };
}

function cloneNamespaceData(ns: Ref<TsNamespaceData>): TsNamespaceData {
  let values = new Map<string, Ty>();
  for (const [k, v] of ns.values) values.set(k, v);
  let types = new Map<string, GenericTypeDecl>();
  for (const [k, v] of ns.types) types.set(k, cloneGenericDecl(v));
  return { values, types };
}

// ============================================================================
// Checker State
// ============================================================================

type NarrowingMap = Map<string, Ty>;

type TsChecker = {
  file: string;
  options: TsCheckOptions;
  config?: TsConfig;
  arena: TypeArena;
  scopes: ScopeFrame[];
  diagnostics: TsCheckDiagnostic[];
  returnStack: (Ty | undefined)[];
  asyncStack: boolean[];
  thisStack: Ty[];
  moduleCache: Map<string, ModuleExports>;
  checkingModules: Set<string>;
  fileReports: Map<string, TsCheckFileReport>;
  allDiagnostics: TsCheckDiagnostic[];
};

function newChecker(
  file: string,
  options: TsCheckOptions,
  config?: TsConfig,
): TsChecker {
  let arena = newArena();
  let globalScope = newScopeFrame();
  seedGlobals(arena, globalScope);
  return {
    file,
    options,
    config,
    arena,
    scopes: [globalScope],
    diagnostics: [],
    returnStack: [],
    asyncStack: [],
    thisStack: [],
    moduleCache: new Map<string, ModuleExports>(),
    checkingModules: new Set<string>(),
    fileReports: new Map<string, TsCheckFileReport>(),
    allDiagnostics: [],
  };
}

function seedGlobals(arena: Mut<TypeArena>, scope: Mut<ScopeFrame>): void {
  const anyRest: TsParamDef = {
    name: "args",
    type: mkArray(arena, TY_ANY),
    optional: false,
    rest: true,
  };
  const voidFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: TY_VOID,
  });
  const anyFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: TY_ANY,
  });
  const strFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: TY_STRING,
  });
  const numFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: TY_NUMBER,
  });
  const boolFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: TY_BOOLEAN,
  });

  // console
  const consoleTy = mkObject(
    arena,
    [
      { name: "log", type: voidFn, optional: false, readonly: false },
      { name: "error", type: voidFn, optional: false, readonly: false },
      { name: "warn", type: voidFn, optional: false, readonly: false },
      { name: "info", type: voidFn, optional: false, readonly: false },
      { name: "debug", type: voidFn, optional: false, readonly: false },
    ],
    "Console",
  );
  scope.values.set("console", consoleTy);

  // Math
  const mathTy = mkObject(
    arena,
    [
      { name: "PI", type: TY_NUMBER, optional: false, readonly: true },
      { name: "E", type: TY_NUMBER, optional: false, readonly: true },
      { name: "abs", type: numFn, optional: false, readonly: false },
      { name: "floor", type: numFn, optional: false, readonly: false },
      { name: "ceil", type: numFn, optional: false, readonly: false },
      { name: "round", type: numFn, optional: false, readonly: false },
      { name: "min", type: numFn, optional: false, readonly: false },
      { name: "max", type: numFn, optional: false, readonly: false },
      { name: "sqrt", type: numFn, optional: false, readonly: false },
      { name: "pow", type: numFn, optional: false, readonly: false },
      { name: "random", type: numFn, optional: false, readonly: false },
    ],
    "Math",
  );
  scope.values.set("Math", mathTy);

  // JSON
  const jsonTy = mkObject(
    arena,
    [
      { name: "parse", type: anyFn, optional: false, readonly: false },
      { name: "stringify", type: strFn, optional: false, readonly: false },
    ],
    "JSON",
  );
  scope.values.set("JSON", jsonTy);

  // Object
  const strArrTy = mkArray(arena, TY_STRING);
  const anyArrTy = mkArray(arena, TY_ANY);
  const entryTupleTy = mkTuple(arena, [
    { type: TY_STRING, optional: false, rest: false },
    { type: TY_ANY, optional: false, rest: false },
  ]);
  const entryArrTy = mkArray(arena, entryTupleTy);
  const objKeysFn = mkFunc(arena, {
    typeParams: [],
    params: [{ name: "o", type: TY_ANY, optional: false, rest: false }],
    ret: strArrTy,
  });
  const objValuesFn = mkFunc(arena, {
    typeParams: [],
    params: [{ name: "o", type: TY_ANY, optional: false, rest: false }],
    ret: anyArrTy,
  });
  const objEntriesFn = mkFunc(arena, {
    typeParams: [],
    params: [{ name: "o", type: TY_ANY, optional: false, rest: false }],
    ret: entryArrTy,
  });
  const objectStaticTy = mkObject(
    arena,
    [
      { name: "keys", type: objKeysFn, optional: false, readonly: false },
      { name: "values", type: objValuesFn, optional: false, readonly: false },
      { name: "entries", type: objEntriesFn, optional: false, readonly: false },
      { name: "assign", type: anyFn, optional: false, readonly: false },
      { name: "freeze", type: anyFn, optional: false, readonly: false },
      { name: "fromEntries", type: anyFn, optional: false, readonly: false },
    ],
    "ObjectConstructor",
  );
  scope.values.set("Object", objectStaticTy);

  // Array
  const arrayIsArrayFn = mkFunc(arena, {
    typeParams: [],
    params: [{ name: "arg", type: TY_ANY, optional: false, rest: false }],
    ret: TY_BOOLEAN,
  });
  const arrayFromFn = mkFunc(arena, {
    typeParams: [],
    params: [cloneParamDef(anyRest)],
    ret: anyArrTy,
  });
  const arrayStaticTy = mkObject(
    arena,
    [
      { name: "isArray", type: arrayIsArrayFn, optional: false, readonly: false },
      { name: "from", type: arrayFromFn, optional: false, readonly: false },
      { name: "of", type: arrayFromFn, optional: false, readonly: false },
    ],
    "ArrayConstructor",
  );
  scope.values.set("Array", arrayStaticTy);

  // Promise
  const tpT = allocTy(arena, { kind: "typeParam", name: "T" });
  const promT = allocTy(arena, { kind: "promise", inner: tpT });
  const promAny = allocTy(arena, { kind: "promise", inner: TY_ANY });
  const promiseResolveFn = mkFunc(arena, {
    typeParams: [{ name: "T" }],
    params: [{ name: "value", type: tpT, optional: true, rest: false }],
    ret: promT,
  });
  const promiseStaticTy = mkObject(
    arena,
    [
      { name: "resolve", type: promiseResolveFn, optional: false, readonly: false },
      { name: "reject", type: anyFn, optional: false, readonly: false },
      { name: "all", type: anyFn, optional: false, readonly: false },
    ],
    "PromiseConstructor",
    undefined,
    undefined,
    false,
    [],
    [{ typeParams: [], params: [cloneParamDef(anyRest)], ret: promAny }],
  );
  scope.values.set("Promise", promiseStaticTy);

  // Error, Date, RegExp, Map, Set constructors & types
  const errorTy = mkObject(
    arena,
    [
      { name: "name", type: TY_STRING, optional: false, readonly: false },
      { name: "message", type: TY_STRING, optional: false, readonly: false },
      { name: "stack", type: TY_STRING, optional: true, readonly: false },
    ],
    "Error",
  );
  scope.types.set("Error", { typeParams: [], body: errorTy });
  scope.values.set(
    "Error",
    mkObject(
      arena,
      [],
      "ErrorConstructor",
      undefined,
      undefined,
      false,
      [{ typeParams: [], params: [{ name: "message", type: TY_STRING, optional: true, rest: false }], ret: errorTy }],
      [{ typeParams: [], params: [{ name: "message", type: TY_STRING, optional: true, rest: false }], ret: errorTy }],
    ),
  );

  const dateTy = mkObject(
    arena,
    [
      { name: "getTime", type: numFn, optional: false, readonly: false },
      { name: "toISOString", type: strFn, optional: false, readonly: false },
    ],
    "Date",
  );
  scope.types.set("Date", { typeParams: [], body: dateTy });
  scope.values.set(
    "Date",
    mkObject(
      arena,
      [{ name: "now", type: numFn, optional: false, readonly: false }],
      "DateConstructor",
      undefined,
      undefined,
      false,
      [],
      [{ typeParams: [], params: [cloneParamDef(anyRest)], ret: dateTy }],
    ),
  );

  const regexpTy = mkObject(
    arena,
    [
      { name: "test", type: boolFn, optional: false, readonly: false },
      { name: "exec", type: anyFn, optional: false, readonly: false },
      { name: "source", type: TY_STRING, optional: false, readonly: true },
      { name: "flags", type: TY_STRING, optional: false, readonly: true },
    ],
    "RegExp",
  );
  scope.types.set("RegExp", { typeParams: [], body: regexpTy });
  scope.values.set(
    "RegExp",
    mkObject(
      arena,
      [],
      "RegExpConstructor",
      undefined,
      undefined,
      false,
      [],
      [{ typeParams: [], params: [cloneParamDef(anyRest)], ret: regexpTy }],
    ),
  );

  const mapK = allocTy(arena, { kind: "typeParam", name: "K" });
  const mapV = allocTy(arena, { kind: "typeParam", name: "V" });
  const mapTy = allocTy(arena, { kind: "map", key: mapK, val: mapV });
  scope.values.set(
    "Map",
    mkObject(
      arena,
      [],
      "MapConstructor",
      undefined,
      undefined,
      false,
      [],
      [
        {
          typeParams: [{ name: "K" }, { name: "V" }],
          params: [cloneParamDef(anyRest)],
          ret: mapTy,
        },
      ],
    ),
  );
  const setT = allocTy(arena, { kind: "typeParam", name: "T" });
  const setTy = allocTy(arena, { kind: "set", elem: setT });
  scope.values.set(
    "Set",
    mkObject(
      arena,
      [],
      "SetConstructor",
      undefined,
      undefined,
      false,
      [],
      [
        {
          typeParams: [{ name: "T" }],
          params: [cloneParamDef(anyRest)],
          ret: setTy,
        },
      ],
    ),
  );

  // Primitive value constructors and global functions
  scope.values.set("String", strFn);
  scope.values.set("Number", numFn);
  scope.values.set("Boolean", boolFn);
  scope.values.set("BigInt", anyFn);
  scope.values.set("Symbol", anyFn);
  scope.values.set("parseInt", numFn);
  scope.values.set("parseFloat", numFn);
  scope.values.set("isNaN", boolFn);
  scope.values.set("isFinite", boolFn);
  scope.values.set("setTimeout", numFn);
  scope.values.set("clearTimeout", voidFn);
  scope.values.set("undefined", TY_UNDEFINED);
  scope.values.set("NaN", TY_NUMBER);
  scope.values.set("Infinity", TY_NUMBER);
  scope.values.set("globalThis", TY_ANY);
  scope.values.set("process", TY_ANY);
}

function addDiag(
  c: Mut<TsChecker>,
  code: string,
  message: string,
  start: usize,
  end: usize,
): void {
  c.diagnostics.push({
    code,
    file: c.file,
    message,
    start,
    end,
  });
}

function pushScope(c: Mut<TsChecker>): void {
  c.scopes.push(newScopeFrame());
}

function popScope(c: Mut<TsChecker>): void {
  if (c.scopes.length > 1) c.scopes.pop();
}

function currentScope(c: Mut<TsChecker>): Mut<ScopeFrame> {
  return c.scopes[c.scopes.length - 1];
}

function defineValue(
  c: Mut<TsChecker>,
  name: string,
  ty: Ty,
  isConst: boolean = false,
): void {
  const top = currentScope(c);
  top.values.set(name, ty);
  if (isConst) top.constBindings.add(name);
  else top.constBindings.delete(name);
}

function lookupValue(c: Ref<TsChecker>, name: string): Ty | undefined {
  let i = c.scopes.length;
  while (i > 0) {
    i--;
    const hit = c.scopes[i].values.get(name);
    if (hit !== undefined) return hit;
  }
  return undefined;
}

function isConstBinding(c: Ref<TsChecker>, name: string): boolean {
  let i = c.scopes.length;
  while (i > 0) {
    i--;
    if (c.scopes[i].values.has(name)) {
      return c.scopes[i].constBindings.has(name);
    }
  }
  return false;
}

function lookupType(
  c: Ref<TsChecker>,
  name: string,
): GenericTypeDecl | undefined {
  // Handle qualified names like `Ns.Sub.Type`
  if (name.includes(".")) {
    const parts = name.split(".");
    let ns = lookupNamespace(c, parts[0]);
    if (ns === undefined) return undefined;
    for (let i: usize = 1; i + 1 < parts.length; i++) {
      // Nested namespace lookup by qualified key
      const joined = parts.slice(0, (i + 1) as i64).join(".");
      const next = lookupNamespace(c, joined);
      if (next === undefined) return undefined;
      ns = next;
    }
    const last = parts[parts.length - 1];
    const hit = ns!.types.get(last);
    return hit !== undefined ? cloneGenericDecl(hit!) : undefined;
  }
  let i = c.scopes.length;
  while (i > 0) {
    i--;
    const hit = c.scopes[i].types.get(name);
    if (hit !== undefined) return cloneGenericDecl(hit!);
  }
  return undefined;
}

function lookupNamespace(
  c: Ref<TsChecker>,
  name: string,
): TsNamespaceData | undefined {
  let i = c.scopes.length;
  while (i > 0) {
    i--;
    const hit = c.scopes[i].namespaces.get(name);
    if (hit !== undefined) return cloneNamespaceData(hit!);
  }
  return undefined;
}

// ============================================================================
// Resolving TypeNodes to Ty
// ============================================================================

function propNameStr(key: Ref<PropertyName>): string | undefined {
  if (typeof key === "string") return key;
  if (key.kind === "string") return key.value;
  if (key.kind === "int") return `${key.value}`;
  if (key.kind === "float") return `${key.value}`;
  if (key.kind === "ident") return key.name;
  return undefined;
}

function resolveTypeParams(
  c: Mut<TsChecker>,
  tps: Ref<TypeParam[]>,
): TsTypeParamDef[] {
  let out: TsTypeParamDef[] = [];
  for (const tp of tps) {
    const constraint =
      tp.constraint !== undefined ? resolveTypeNode(c, tp.constraint!) : undefined;
    const defaultTy =
      tp.default !== undefined ? resolveTypeNode(c, tp.default!) : undefined;
    out.push({ name: tp.name, constraint, defaultTy });
  }
  return out;
}

function bindTypeParamsInScope(
  c: Mut<TsChecker>,
  tps: Ref<TsTypeParamDef[]>,
): void {
  for (const tp of tps) {
    const ty = allocTy(c.arena, {
      kind: "typeParam",
      name: tp.name,
      constraint: tp.constraint,
    });
    currentScope(c).types.set(tp.name, { typeParams: [], body: ty });
  }
}

function resolveParams(c: Mut<TsChecker>, params: Ref<Param[]>): TsParamDef[] {
  let out: TsParamDef[] = [];
  for (const p of params) {
    const pname =
      p.pattern.kind === "ident" ? p.pattern.name : "_param";
    if (pname === "this") continue;
    let pty: Ty = TY_ANY;
    if (p.type !== undefined) {
      pty = resolveTypeNode(c, p.type!);
    } else if (p.default !== undefined) {
      const defTy = checkExpr(c, p.default!, undefined);
      pty = widenLiteral(c.arena, defTy);
    }
    out.push({
      name: pname,
      type: pty,
      optional: p.optional || p.default !== undefined,
      rest: p.rest,
    });
  }
  return out;
}

function resolveTypeMembers(
  c: Mut<TsChecker>,
  members: Ref<TypeMember[]>,
  name?: string,
): Ty {
  let props: TsProp[] = [];
  let indexKey: Ty | undefined = undefined;
  let indexVal: Ty | undefined = undefined;
  let indexReadonly = false;
  let callSigs: TsSig[] = [];
  let constructSigs: TsSig[] = [];

  for (const m of members) {
    if (m.kind === "property") {
      const pname = propNameStr(m.name);
      if (pname === undefined) continue;
      const pty = m.type !== undefined ? resolveTypeNode(c, m.type!) : TY_ANY;
      props.push({
        name: pname!,
        type: pty,
        optional: m.optional,
        readonly: m.readonly,
      });
    } else if (m.kind === "method") {
      const mname = propNameStr(m.name);
      if (mname === undefined) continue;
      pushScope(c);
      const tps = resolveTypeParams(c, m.typeParams);
      bindTypeParamsInScope(c, tps);
      const ps = resolveParams(c, m.params);
      const ret =
        m.returns !== undefined ? resolveTypeNode(c, m.returns!) : TY_ANY;
      popScope(c);
      const fty = mkFunc(c.arena, { typeParams: tps, params: ps, ret });
      props.push({
        name: mname!,
        type: fty,
        optional: m.optional,
        readonly: false,
      });
    } else if (m.kind === "index") {
      const kt =
        m.params.length > 0 && m.params[0].type !== undefined
          ? resolveTypeNode(c, m.params[0].type!)
          : TY_STRING;
      const vt = resolveTypeNode(c, m.type);
      indexKey = kt;
      indexVal = vt;
      indexReadonly = m.readonly;
    } else if (m.kind === "call" || m.kind === "construct") {
      pushScope(c);
      const tps = resolveTypeParams(c, m.typeParams);
      bindTypeParamsInScope(c, tps);
      const ps = resolveParams(c, m.params);
      const ret =
        m.returns !== undefined ? resolveTypeNode(c, m.returns!) : TY_ANY;
      popScope(c);
      const sig: TsSig = { typeParams: tps, params: ps, ret };
      if (m.kind === "call") callSigs.push(sig);
      else constructSigs.push(sig);
    } else if (m.kind === "get") {
      const gname = propNameStr(m.name);
      if (gname === undefined) continue;
      const rty =
        m.returns !== undefined ? resolveTypeNode(c, m.returns!) : TY_ANY;
      props.push({ name: gname!, type: rty, optional: false, readonly: true });
    }
  }
  return mkObject(
    c.arena,
    props,
    name,
    indexKey,
    indexVal,
    indexReadonly,
    callSigs,
    constructSigs,
    false,
  );
}

function resolveTypeNode(c: Mut<TsChecker>, node: Ref<TypeNode>): Ty {
  switch (node.kind) {
    case "ref": {
      const name = node.name;
      if (name === "any") return TY_ANY;
      if (name === "unknown") return TY_UNKNOWN;
      if (name === "never") return TY_NEVER;
      if (name === "void") return TY_VOID;
      if (name === "undefined") return TY_UNDEFINED;
      if (name === "null") return TY_NULL;
      if (name === "boolean" || name === "bool") return TY_BOOLEAN;
      if (
        name === "number" ||
        name === "i8" ||
        name === "i16" ||
        name === "i32" ||
        name === "i64" ||
        name === "u8" ||
        name === "u16" ||
        name === "u32" ||
        name === "u64" ||
        name === "f32" ||
        name === "f64" ||
        name === "usize" ||
        name === "isize"
      )
        return TY_NUMBER;
      if (name === "string") return TY_STRING;
      if (name === "bigint") return TY_BIGINT;
      if (name === "symbol") return TY_SYMBOL;
      if (name === "object" || name === "Object") return TY_OBJECT_PRIM;
      if (name === "Function") {
        const anyArr = mkArray(c.arena, TY_ANY);
        return mkFunc(c.arena, {
          typeParams: [],
          params: [
            {
              name: "args",
              type: anyArr,
              optional: false,
              rest: true,
            },
          ],
          ret: TY_ANY,
        });
      }

      let resolvedArgs: Ty[] = [];
      for (const a of node.args) resolvedArgs.push(resolveTypeNode(c, a));

      const util = evalUtilityType(
        c.arena,
        name,
        resolvedArgs,
        c.options.strictNullChecks,
      );
      if (util !== undefined) return util!;

      const decl = lookupType(c, name);
      if (decl === undefined) {
        // Could be an enum or class in value scope
        const val = lookupValue(c, name);
        if (val !== undefined && c.arena.nodes[val!].kind === "enum") {
          return val!;
        }
        addDiag(
          c,
          "TS2304",
          `Cannot find name '${name}'.`,
          node.start,
          node.end,
        );
        return TY_ANY;
      }

      if (decl!.typeParams.length === 0) return decl!.body;
      let subst = new Map<string, Ty>();
      for (let i: usize = 0; i < decl!.typeParams.length; i++) {
        const tp: Ref<TsTypeParamDef> = decl!.typeParams[i];
        const argTy =
          i < resolvedArgs.length
            ? resolvedArgs[i]
            : tp.defaultTy !== undefined
              ? tp.defaultTy!
              : TY_ANY;
        if (tp.constraint !== undefined && i < resolvedArgs.length) {
          let seen = new Set<string>();
          if (
            !isAssignable(
              c.arena,
              argTy,
              tp.constraint!,
              c.options.strictNullChecks,
              seen,
            )
          ) {
            const msg = `Type '${typeToString(c.arena, argTy)}' does not satisfy the constraint '${typeToString(c.arena, tp.constraint!)}'.`;
            addDiag(c, "TS2344", msg, node.args[i].start, node.args[i].end);
          }
        }
        subst.set(tp.name, argTy);
      }
      return substituteTy(c.arena, decl!.body, subst);
    }
    case "literal": {
      const v: Ref<Expr> = node.value;
      if (v.kind === "string") return mkLitStr(c.arena, v.value);
      if (v.kind === "int") {
        const f = Number(`${v.value}`) ?? 0.0;
        return mkLitNum(c.arena, f, `${v.value}`);
      }
      if (v.kind === "float") return mkLitNum(c.arena, v.value, `${v.value}`);
      if (v.kind === "bool") return mkLitBool(c.arena, v.value);
      if (v.kind === "null") return TY_NULL;
      if (v.kind === "unary" && v.op === "-") {
        if (v.operand.kind === "int") {
          const f = -(Number(`${v.operand.value}`) ?? 0.0);
          return mkLitNum(c.arena, f, `-${v.operand.value}`);
        }
        if (v.operand.kind === "float") {
          const f = -v.operand.value;
          return mkLitNum(c.arena, f, `${f}`);
        }
      }
      return TY_ANY;
    }
    case "array": {
      const elemTy = resolveTypeNode(c, node.element);
      return mkArray(c.arena, elemTy, false);
    }
    case "tuple": {
      let elems: TsTupleElem[] = [];
      for (const e of node.elements) {
        elems.push({
          type: resolveTypeNode(c, e.type),
          optional: e.optional,
          rest: e.rest,
          name: e.name,
        });
      }
      return mkTuple(c.arena, elems, false);
    }
    case "object":
      return resolveTypeMembers(c, node.members);
    case "function": {
      pushScope(c);
      const tps = resolveTypeParams(c, node.typeParams);
      bindTypeParamsInScope(c, tps);
      const ps = resolveParams(c, node.params);
      const ret = resolveTypeNode(c, node.returns);
      popScope(c);
      if (node.construct) {
        return mkObject(
          c.arena,
          [],
          undefined,
          undefined,
          undefined,
          false,
          [],
          [{ typeParams: tps, params: ps, ret }],
        );
      }
      return mkFunc(c.arena, { typeParams: tps, params: ps, ret });
    }
    case "union": {
      let ms: Ty[] = [];
      for (const t of node.types) ms.push(resolveTypeNode(c, t));
      return makeUnion(c.arena, ms);
    }
    case "intersection": {
      let ms: Ty[] = [];
      for (const t of node.types) ms.push(resolveTypeNode(c, t));
      return makeIntersection(c.arena, ms);
    }
    case "operator": {
      const inner = resolveTypeNode(c, node.type);
      if (node.op === "keyof") return evalKeyof(c.arena, inner);
      if (node.op === "readonly") {
        const res = evalUtilityType(
          c.arena,
          "Readonly",
          [inner],
          c.options.strictNullChecks,
        );
        return res !== undefined ? res! : inner;
      }
      return inner;
    }
    case "indexed": {
      const obj = resolveTypeNode(c, node.object);
      const idx = resolveTypeNode(c, node.index);
      return evalIndexedAccess(c.arena, obj, idx, c.options.strictNullChecks);
    }
    case "query": {
      if (node.target.kind === "ref") {
        const parts = node.target.name.split(".");
        let cur = lookupValue(c, parts[0]);
        if (cur === undefined) return TY_ANY;
        let ty = cur!;
        for (let i: usize = 1; i < parts.length; i++) {
          ty = readPropertyType(
            c,
            ty,
            parts[i],
            node.start,
            node.end,
            false,
            true,
          );
        }
        return ty;
      }
      return TY_ANY;
    }
    case "conditional": {
      const checkTy = resolveTypeNode(c, node.check);
      const extTy = resolveTypeNode(c, node.extends);
      const thenTy = resolveTypeNode(c, node.then);
      const elseTy = resolveTypeNode(c, node.else);
      let seen = new Set<string>();
      return isAssignable(
        c.arena,
        checkTy,
        extTy,
        c.options.strictNullChecks,
        seen,
      )
        ? thenTy
        : elseTy;
    }
    case "template":
      return TY_STRING;
    case "predicate":
      return TY_BOOLEAN;
    case "mapped": {
      const constr = resolveTypeNode(c, node.constraint);
      const keys = extractLiteralStrings(c.arena, constr);
      if (keys.length > 0 && node.type !== undefined) {
        let props: TsProp[] = [];
        for (const k of keys) {
          pushScope(c);
          const kTy = mkLitStr(c.arena, k);
          currentScope(c).types.set(node.name, {
            typeParams: [],
            body: kTy,
          });
          const vty = resolveTypeNode(c, node.type!);
          popScope(c);
          props.push({
            name: k,
            type: vty,
            optional: node.optional === "+",
            readonly: node.readonly === "+",
          });
        }
        return mkObject(c.arena, props);
      }
      return mkObject(c.arena, [], undefined, TY_STRING, TY_ANY, false);
    }
    case "infer":
    case "import":
      return TY_ANY;
  }
}

// ============================================================================
// Declaration Hoisting & Merging (Interfaces, Namespaces, Classes, Enums, Functions)
// ============================================================================

function mergeObjectTypes(
  arena: Mut<TypeArena>,
  baseTy: Ty,
  extraTy: Ty,
  name?: string,
): Ty {
  const bn = cloneTypeDesc(arena.nodes[baseTy]);
  const en = cloneTypeDesc(arena.nodes[extraTy]);
  if (bn.kind !== "object" || en.kind !== "object") return extraTy;
  let propsMap = new Map<string, TsProp>();
  let order: string[] = [];
  for (const p of bn.props) {
    order.push(p.name);
    propsMap.set(p.name, cloneProp(p));
  }
  for (const p of en.props) {
    if (!propsMap.has(p.name)) order.push(p.name);
    propsMap.set(p.name, cloneProp(p));
  }
  let props: TsProp[] = [];
  for (const k of order) {
    const p = propsMap.get(k);
    if (p !== undefined) props.push(cloneProp(p));
  }
  let calls: TsSig[] = [];
  for (const s of bn.callSigs) calls.push(cloneSig(s));
  for (const s of en.callSigs) calls.push(cloneSig(s));
  let ctors: TsSig[] = [];
  for (const s of bn.constructSigs) ctors.push(cloneSig(s));
  for (const s of en.constructSigs) ctors.push(cloneSig(s));
  const ik = en.indexKey ?? bn.indexKey;
  const iv = en.indexVal ?? bn.indexVal;
  const ir = bn.indexReadonly || en.indexReadonly;
  return mkObject(arena, props, name ?? bn.name, ik, iv, ir, calls, ctors, false);
}

function newModuleExports(): ModuleExports {
  return {
    values: new Map<string, Ty>(),
    types: new Map<string, GenericTypeDecl>(),
  };
}

function canonicalPrimitiveTy(node: Ref<TypeNode>): Ty | undefined {
  if (node.kind !== "ref" || node.args.length > 0) return undefined;
  const name = node.name;
  if (name === "any") return TY_ANY;
  if (name === "unknown") return TY_UNKNOWN;
  if (name === "never") return TY_NEVER;
  if (name === "void") return TY_VOID;
  if (name === "undefined") return TY_UNDEFINED;
  if (name === "null") return TY_NULL;
  if (name === "boolean" || name === "bool") return TY_BOOLEAN;
  if (
    name === "number" ||
    name === "i8" ||
    name === "i16" ||
    name === "i32" ||
    name === "i64" ||
    name === "u8" ||
    name === "u16" ||
    name === "u32" ||
    name === "u64" ||
    name === "f32" ||
    name === "f64" ||
    name === "usize" ||
    name === "isize"
  )
    return TY_NUMBER;
  if (name === "string") return TY_STRING;
  if (name === "bigint") return TY_BIGINT;
  if (name === "symbol") return TY_SYMBOL;
  if (name === "object" || name === "Object") return TY_OBJECT_PRIM;
  return undefined;
}

function preRegisterStmt(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  exports: Mut<ModuleExports>,
): void {
  if (s.kind === "export") {
    preRegisterStmt(c, s.body, exports);
    return;
  }
  if (s.kind === "declare") {
    preRegisterStmt(c, s.body, exports);
    return;
  }
  if (s.kind === "exportDefault" && s.declaration !== undefined) {
    preRegisterStmt(c, s.declaration!, exports);
    return;
  }
  if (s.kind === "interface") {
    if (!currentScope(c).types.has(s.name)) {
      const placeholder = mkObject(c.arena, [], s.name);
      currentScope(c).types.set(s.name, { typeParams: [], body: placeholder });
    }
  } else if (s.kind === "class" && s.name !== undefined) {
    if (!currentScope(c).types.has(s.name!)) {
      const placeholder = mkObject(c.arena, [], s.name!);
      currentScope(c).types.set(s.name!, { typeParams: [], body: placeholder });
    }
  } else if (s.kind === "typeAlias") {
    if (!currentScope(c).types.has(s.name)) {
      const prim = canonicalPrimitiveTy(s.type);
      const body = prim !== undefined ? prim! : mkObject(c.arena, [], s.name);
      currentScope(c).types.set(s.name, { typeParams: [], body });
    }
  } else if (s.kind === "enum") {
    registerEnum(c, s, false, exports, false);
  }
}

function hoistStmt(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
  isExport: boolean,
  isDefault: boolean,
): void {
  if (s.kind === "export") {
    hoistStmt(c, s.body, exports, recordExports, true, isDefault);
    return;
  }
  if (s.kind === "exportDefault" && s.declaration !== undefined) {
    hoistStmt(c, s.declaration!, exports, recordExports, true, true);
    return;
  }
  if (s.kind === "declare") {
    hoistStmt(c, s.body, exports, recordExports, isExport, isDefault);
    return;
  }

  if (s.kind === "import") {
    processImport(c, s);
  } else if (s.kind === "interface") {
    pushScope(c);
    const tps = resolveTypeParams(c, s.typeParams);
    bindTypeParamsInScope(c, tps);
    let body = resolveTypeMembers(c, s.members, s.name);
    // Merge extended base interfaces
    for (const ext of s.extends) {
      const baseTy = resolveTypeNode(c, ext);
      body = mergeObjectTypes(c.arena, baseTy, body, s.name);
    }
    popScope(c);

    // Declaration merging: merge with any existing interface of the same name in this scope
    // and backpatch the placeholder slot in place so recursive and forward references resolve.
    const existingRef = currentScope(c).types.get(s.name);
    const existing =
      existingRef !== undefined ? cloneGenericDecl(existingRef!) : undefined;
    let finalBody = body;
    let finalTps = tps;
    if (existing !== undefined) {
      const exNode: Ref<TsTypeDesc> = c.arena.nodes[existing!.body];
      if (
        exNode.kind === "object" &&
        (exNode.props.length > 0 ||
          exNode.callSigs.length > 0 ||
          exNode.indexVal !== undefined)
      ) {
        finalBody = mergeObjectTypes(c.arena, existing!.body, body, s.name);
      }
      if (finalTps.length === 0 && existing!.typeParams.length > 0) {
        finalTps = [];
        for (const tp of existing!.typeParams)
          finalTps.push(cloneTypeParamDef(tp));
      }
      if (existing!.body >= 12) {
        c.arena.nodes[existing!.body] = cloneTypeDesc(c.arena.nodes[finalBody]);
        finalBody = existing!.body;
      }
    }
    const decl: GenericTypeDecl = { typeParams: finalTps, body: finalBody };
    currentScope(c).types.set(s.name, cloneGenericDecl(decl));
    if (recordExports && isExport) {
      exports.types.set(s.name, cloneGenericDecl(decl));
      if (isDefault) exports.defaultType = cloneGenericDecl(decl);
    }
  } else if (s.kind === "typeAlias") {
    pushScope(c);
    const tps = resolveTypeParams(c, s.typeParams);
    bindTypeParamsInScope(c, tps);
    let body = resolveTypeNode(c, s.type);
    popScope(c);
    const existingRef = currentScope(c).types.get(s.name);
    if (body >= 12 && existingRef !== undefined && existingRef!.body >= 12) {
      const slot = existingRef!.body;
      c.arena.nodes[slot] = cloneTypeDesc(c.arena.nodes[body]);
      body = slot;
    }
    const decl: GenericTypeDecl = { typeParams: tps, body };
    currentScope(c).types.set(s.name, cloneGenericDecl(decl));
    if (recordExports && isExport) {
      exports.types.set(s.name, cloneGenericDecl(decl));
      if (isDefault) exports.defaultType = cloneGenericDecl(decl);
    }
  } else if (s.kind === "enum") {
    registerEnum(c, s, isExport, exports, recordExports);
  } else if (s.kind === "class" && s.name !== undefined) {
    registerClass(c, s, isExport, isDefault, exports, recordExports);
  } else if (s.kind === "function") {
    const fty = signatureOfFunc(c, s);
    defineValue(c, s.name, fty, false);
    if (recordExports && isExport) {
      exports.values.set(s.name, fty);
      if (isDefault) exports.defaultValue = fty;
    }
  } else if (s.kind === "namespace" && !s.quoted && !s.global) {
    registerNamespace(c, s, isExport, exports, recordExports);
  }
}

function hoistDeclarations(
  c: Mut<TsChecker>,
  stmts: Ref<Stmt[]>,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  for (const raw of stmts) preRegisterStmt(c, raw, exports);
  for (const raw of stmts)
    hoistStmt(c, raw, exports, recordExports, false, false);
}

function registerEnum(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  isExport: boolean,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  if (s.kind !== "enum") return;
  let members = new Map<string, Ty>();
  let props: TsProp[] = [];
  let nextNum: f64 = 0.0;
  let isNumeric = true;
  for (const m of s.members) {
    let mty: Ty;
    if (m.init !== undefined) {
      const init: Ref<Expr> = m.init!;
      if (init.kind === "string") {
        isNumeric = false;
        mty = mkLitStr(c.arena, init.value);
      } else if (init.kind === "int") {
        const v = Number(`${init.value}`) ?? 0.0;
        nextNum = v + 1.0;
        mty = mkLitNum(c.arena, v, `${init.value}`);
      } else if (init.kind === "float") {
        nextNum = init.value + 1.0;
        mty = mkLitNum(c.arena, init.value, `${init.value}`);
      } else {
        mty = checkExpr(c, init, undefined);
      }
    } else {
      mty = mkLitNum(c.arena, nextNum, `${nextNum as i64}`);
      nextNum = nextNum + 1.0;
    }
    members.set(m.name, mty);
    props.push({ name: m.name, type: mty, optional: false, readonly: true });
  }
  const enumTy = allocTy(c.arena, {
    kind: "enum",
    name: s.name,
    members,
    isNumeric,
  });
  const enumObjTy = mkObject(c.arena, props, s.name);
  currentScope(c).types.set(s.name, { typeParams: [], body: enumTy });
  defineValue(c, s.name, enumObjTy, true);
  if (recordExports && isExport) {
    exports.types.set(s.name, { typeParams: [], body: enumTy });
    exports.values.set(s.name, enumObjTy);
  }
}

function registerClass(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  isExport: boolean,
  isDefault: boolean,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  if (s.kind !== "class" || s.name === undefined) return;
  const cname = s.name!;
  pushScope(c);
  const tps = resolveTypeParams(c, s.typeParams);
  bindTypeParamsInScope(c, tps);

  let instProps: TsProp[] = [];
  let staticProps: TsProp[] = [];
  let ctorSigs: TsSig[] = [];

  // Inherit from base class if present
  if (s.extends !== undefined) {
    const ext: Ref<Expr> = s.extends!;
    if (ext.kind === "ident") {
      const baseDecl = lookupType(c, ext.name);
      if (baseDecl !== undefined) {
        const bn: Ref<TsTypeDesc> = c.arena.nodes[baseDecl!.body];
        if (bn.kind === "object") {
          for (const p of bn.props) instProps.push(cloneProp(p));
        }
      }
    }
  }

  for (const m of s.members) {
    const isStatic = m.modifiers.includes("static");
    const isReadonly = m.modifiers.includes("readonly");
    if (m.kind === "field") {
      const fname = propNameStr(m.name);
      if (fname === undefined) continue;
      let fty: Ty = TY_ANY;
      if (m.type !== undefined) {
        fty = resolveTypeNode(c, m.type!);
      } else if (m.init !== undefined) {
        const initTy = checkExpr(c, m.init!, undefined);
        fty = widenLiteral(c.arena, initTy);
      }
      const prop: TsProp = {
        name: fname!,
        type: fty,
        optional: m.optional,
        readonly: isReadonly,
      };
      if (isStatic) staticProps.push(prop);
      else instProps.push(prop);
    } else if (m.kind === "method") {
      const mname = propNameStr(m.name);
      if (mname === undefined) continue;
      pushScope(c);
      const mtps = resolveTypeParams(c, m.typeParams);
      bindTypeParamsInScope(c, mtps);
      const ps = resolveParams(c, m.params);
      const ret =
        m.returnType !== undefined
          ? resolveTypeNode(c, m.returnType!)
          : TY_ANY;
      popScope(c);
      const fty = mkFunc(c.arena, { typeParams: mtps, params: ps, ret });
      const prop: TsProp = {
        name: mname!,
        type: fty,
        optional: m.optional,
        readonly: false,
      };
      if (isStatic) staticProps.push(prop);
      else instProps.push(prop);
    } else if (m.kind === "get") {
      const gname = propNameStr(m.name);
      if (gname === undefined) continue;
      const rty =
        m.returnType !== undefined
          ? resolveTypeNode(c, m.returnType!)
          : TY_ANY;
      const prop: TsProp = {
        name: gname!,
        type: rty,
        optional: false,
        readonly: true,
      };
      if (isStatic) staticProps.push(prop);
      else instProps.push(prop);
    } else if (m.kind === "constructor") {
      const ps = resolveParams(c, m.params);
      // Parameter properties (public/private/protected/readonly)
      for (let i: usize = 0; i < m.params.length; i++) {
        const mp: Ref<Param> = m.params[i];
        if (
          mp.pattern.kind === "ident" &&
          (mp.modifiers.includes("public") ||
            mp.modifiers.includes("private") ||
            mp.modifiers.includes("protected") ||
            mp.modifiers.includes("readonly"))
        ) {
          const pty =
            mp.type !== undefined ? resolveTypeNode(c, mp.type!) : TY_ANY;
          instProps.push({
            name: mp.pattern.name,
            type: pty,
            optional: mp.optional,
            readonly: mp.modifiers.includes("readonly"),
          });
        }
      }
      ctorSigs.push({ typeParams: tps.clone(), params: ps, ret: TY_ANY });
    }
  }

  let instTy = mkObject(c.arena, instProps, cname);
  popScope(c);

  const existingClassRef = currentScope(c).types.get(cname);
  if (existingClassRef !== undefined && existingClassRef!.body >= 12) {
    const slot = existingClassRef!.body;
    c.arena.nodes[slot] = cloneTypeDesc(c.arena.nodes[instTy]);
    instTy = slot;
  }

  // Patch constructor return type to instTy
  let finalCtors: TsSig[] = [];
  if (ctorSigs.length === 0) {
    finalCtors.push({ typeParams: tps.clone(), params: [], ret: instTy });
  } else {
    for (const cs of ctorSigs) {
      finalCtors.push({
        typeParams: cs.typeParams.clone(),
        params: cs.params.clone(),
        ret: instTy,
      });
    }
  }
  const ctorTy = mkObject(
    c.arena,
    staticProps,
    `typeof ${cname}`,
    undefined,
    undefined,
    false,
    [],
    finalCtors,
  );

  const decl: GenericTypeDecl = { typeParams: tps, body: instTy };
  currentScope(c).types.set(cname, cloneGenericDecl(decl));
  defineValue(c, cname, ctorTy, true);
  if (recordExports && isExport) {
    exports.types.set(cname, cloneGenericDecl(decl));
    exports.values.set(cname, ctorTy);
    if (isDefault) {
      exports.defaultType = cloneGenericDecl(decl);
      exports.defaultValue = ctorTy;
    }
  }
}

function registerNamespace(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  isExport: boolean,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  if (s.kind !== "namespace" || s.body === undefined) return;
  const nsName = s.name;
  let existing = currentScope(c).namespaces.get(nsName);
  let nsData: TsNamespaceData =
    existing !== undefined
      ? cloneNamespaceData(existing!)
      : {
          values: new Map<string, Ty>(),
          types: new Map<string, GenericTypeDecl>(),
        };

  let nsExports = newModuleExports();

  pushScope(c);
  // Make previously merged namespace members visible inside this merged block
  for (const [k, v] of nsData.values) defineValue(c, k, v, false);
  for (const [k, v] of nsData.types)
    currentScope(c).types.set(k, cloneGenericDecl(v));

  hoistDeclarations(c, s.body!, nsExports, true);
  checkStmts(c, s.body!, nsExports, true);
  popScope(c);

  // Merge new exports into nsData
  for (const [k, v] of nsExports.values) nsData.values.set(k, v);
  for (const [k, v] of nsExports.types) {
    const prev = nsData.types.get(k);
    if (
      prev !== undefined &&
      c.arena.nodes[prev!.body].kind === "object" &&
      c.arena.nodes[v.body].kind === "object"
    ) {
      const merged = mergeObjectTypes(c.arena, prev!.body, v.body, k);
      nsData.types.set(k, { typeParams: v.typeParams.clone(), body: merged });
    } else {
      nsData.types.set(k, cloneGenericDecl(v));
    }
  }

  currentScope(c).namespaces.set(nsName, cloneNamespaceData(nsData));

  // Build / merge value object for the namespace
  let props: TsProp[] = [];
  for (const [k, v] of nsData.values) {
    props.push({ name: k, type: v, optional: false, readonly: false });
  }
  const existingVal = currentScope(c).values.get(nsName);
  let nsValTy = mkObject(c.arena, props, nsName);
  if (existingVal !== undefined && c.arena.nodes[existingVal!].kind === "object") {
    nsValTy = mergeObjectTypes(c.arena, existingVal!, nsValTy, nsName);
  }
  defineValue(c, nsName, nsValTy, true);

  if (recordExports && isExport) {
    exports.values.set(nsName, nsValTy);
  }
}

function signatureOfFunc(c: Mut<TsChecker>, s: Ref<Stmt>): Ty {
  if (s.kind !== "function") return TY_ANY;
  pushScope(c);
  const tps = resolveTypeParams(c, s.typeParams);
  bindTypeParamsInScope(c, tps);
  const ps = resolveParams(c, s.params);
  let ret: Ty;
  if (s.returnType !== undefined) {
    ret = resolveTypeNode(c, s.returnType!);
  } else if (s.body === undefined) {
    ret = TY_ANY;
  } else {
    ret = inferBodyReturnHint(c, s.body!, s.async);
  }
  popScope(c);
  return mkFunc(c.arena, { typeParams: tps, params: ps, ret });
}

function inferBodyReturnHint(
  c: Mut<TsChecker>,
  body: Ref<Stmt[]>,
  isAsync: boolean,
): Ty {
  let hasReturnValue = false;
  for (const st of body) {
    if (st.kind === "return" && st.value !== undefined) {
      hasReturnValue = true;
      break;
    }
    if (st.kind === "if" || st.kind === "switch" || st.kind === "try" || st.kind === "for" || st.kind === "while") {
      hasReturnValue = true;
      break;
    }
  }
  if (!hasReturnValue) {
    return isAsync ? allocTy(c.arena, { kind: "promise", inner: TY_VOID }) : TY_VOID;
  }
  return TY_ANY;
}

// ============================================================================
// Multi-file Imports & Exports
// ============================================================================

function resolveTsImport(
  fromFile: string,
  spec: string,
  config: Ref<TsConfig | undefined>,
): string | undefined {
  let targetSpec = spec;
  if (
    !spec.startsWith(".") &&
    !spec.startsWith("/") &&
    config !== undefined
  ) {
    const aliased = aliasOf(config!, fromFile, spec);
    if (aliased !== undefined) {
      targetSpec = aliased!;
    } else {
      return undefined;
    }
  }
  if (!targetSpec.startsWith(".") && !targetSpec.startsWith("/")) {
    return undefined;
  }
  const base = resolve(dirname(fromFile), targetSpec);
  let candidates: string[] = [base];
  // TS ESM convention: `./foo.js` -> `./foo.ts` / `./foo.tsx`
  if (/\.(js|jsx|mjs|cjs)$/.test(base)) {
    const stem = base.replace(/\.(js|jsx|mjs|cjs)$/, "");
    candidates.push(`${stem}.ts`);
    candidates.push(`${stem}.tsx`);
    candidates.push(`${stem}.mts`);
  }
  candidates.push(`${base}.ts`);
  candidates.push(`${base}.tsx`);
  candidates.push(`${base}.mts`);
  candidates.push(`${base}.d.ts`);
  candidates.push(join(base, "index.ts"));
  candidates.push(join(base, "index.tsx"));
  candidates.push(join(base, "index.mts"));
  candidates.push(join(base, "index.d.ts"));
  for (const cand of candidates) {
    if (existsSync(cand)) {
      try {
        if (statSync(cand).isFile()) return cand;
      } catch (_e) {}
    }
  }
  return undefined;
}

function loadModuleExports(
  c: Mut<TsChecker>,
  targetFile: string,
): ModuleExports {
  const cached = c.moduleCache.get(targetFile);
  if (cached !== undefined) return cloneModuleExports(cached!);
  if (c.checkingModules.has(targetFile)) {
    return {
      values: new Map<string, Ty>(),
      types: new Map<string, GenericTypeDecl>(),
      cyclic: true,
    };
  }
  const savedFile = c.file;
  const savedDiags = c.diagnostics.clone();
  const savedScopes = c.scopes.clone();
  const savedReturns = c.returnStack.clone();
  const savedAsync = c.asyncStack.clone();
  const savedThis = c.thisStack.clone();

  let globalScope = newScopeFrame();
  seedGlobals(c.arena, globalScope);
  c.file = targetFile;
  c.diagnostics = [];
  c.scopes = [globalScope];
  c.returnStack = [];
  c.asyncStack = [];
  c.thisStack = [];

  const exports = checkSingleFileIntoChecker(c, targetFile);

  c.file = savedFile;
  c.diagnostics = savedDiags;
  c.scopes = savedScopes;
  c.returnStack = savedReturns;
  c.asyncStack = savedAsync;
  c.thisStack = savedThis;

  return exports;
}

function cloneModuleExports(m: Ref<ModuleExports>): ModuleExports {
  let values = new Map<string, Ty>();
  for (const [k, v] of m.values) values.set(k, v);
  let types = new Map<string, GenericTypeDecl>();
  for (const [k, v] of m.types) types.set(k, cloneGenericDecl(v));
  const defaultType =
    m.defaultType !== undefined ? cloneGenericDecl(m.defaultType!) : undefined;
  return {
    values,
    types,
    defaultValue: m.defaultValue,
    defaultType,
  };
}

function processImport(c: Mut<TsChecker>, s: Ref<Stmt>): void {
  if (s.kind !== "import") return;
  const spec = s.module;
  const isRelative = spec.startsWith(".") || spec.startsWith("/");
  const resolved = resolveTsImport(c.file, spec, c.config);

  if (resolved === undefined) {
    if (isRelative) {
      addDiag(
        c,
        "TS2307",
        `Cannot find module '${spec}' or its corresponding type declarations.`,
        s.start,
        s.end,
      );
    }
    // Bind imported names as `any` so external packages or missing modules don't cascade errors
    if (s.default !== undefined) defineValue(c, s.default!, TY_ANY, true);
    if (s.namespace !== undefined) defineValue(c, s.namespace!, TY_ANY, true);
    if (s.named !== undefined) {
      for (const sp of s.named!) {
        const local = sp.alias ?? sp.name;
        if (!s.typeOnly && !sp.typeOnly) defineValue(c, local, TY_ANY, true);
        currentScope(c).types.set(local, { typeParams: [], body: TY_ANY });
      }
    }
    return;
  }

  const mod = loadModuleExports(c, resolved!);
  if (s.default !== undefined) {
    defineValue(c, s.default!, mod.defaultValue ?? TY_ANY, true);
    if (mod.defaultType !== undefined) {
      currentScope(c).types.set(
        s.default!,
        cloneGenericDecl(mod.defaultType!),
      );
    }
  }
  if (s.namespace !== undefined) {
    let props: TsProp[] = [];
    for (const [k, v] of mod.values) {
      props.push({ name: k, type: v, optional: false, readonly: true });
    }
    const nsObjTy = mkObject(c.arena, props, s.namespace!);
    defineValue(c, s.namespace!, nsObjTy, true);
    currentScope(c).namespaces.set(s.namespace!, {
      values: mod.values.clone(),
      types: mod.types.clone(),
    });
  }
  if (s.named !== undefined) {
    for (const sp of s.named!) {
      const local = sp.alias ?? sp.name;
      const valHit = mod.values.get(sp.name);
      const tyHit = mod.types.get(sp.name);
      if (valHit === undefined && tyHit === undefined) {
        if (mod.cyclic === true) {
          defineValue(c, local, TY_ANY, true);
          currentScope(c).types.set(local, { typeParams: [], body: TY_ANY });
        } else {
          addDiag(
            c,
            "TS2305",
            `Module '${spec}' has no exported member '${sp.name}'.`,
            sp.start,
            sp.end,
          );
          defineValue(c, local, TY_ANY, true);
        }
      } else {
        if (valHit !== undefined) defineValue(c, local, valHit!, true);
        if (tyHit !== undefined)
          currentScope(c).types.set(local, cloneGenericDecl(tyHit!));
      }
    }
  }
}

// ============================================================================
// Statement & Expression Checking
// ============================================================================

function stmtsAlwaysTerminate(stmts: Ref<Stmt[]>): boolean {
  for (const s of stmts) {
    if (
      s.kind === "return" ||
      s.kind === "throw" ||
      s.kind === "break" ||
      s.kind === "continue"
    )
      return true;
    if (s.kind === "if" && s.else !== undefined) {
      if (stmtsAlwaysTerminate(s.then) && stmtsAlwaysTerminate(s.else!))
        return true;
    }
    if (s.kind === "block" && stmtsAlwaysTerminate(s.body)) return true;
  }
  return false;
}

function checkStmts(
  c: Mut<TsChecker>,
  stmts: Ref<Stmt[]>,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  for (const s of stmts) {
    checkStmt(c, s, exports, recordExports);
  }
}

function checkLocalStmts(c: Mut<TsChecker>, stmts: Ref<Stmt[]>): void {
  let ignored = newModuleExports();
  hoistDeclarations(c, stmts, ignored, false);
  checkStmts(c, stmts, ignored, false);
}

function bindPattern(
  c: Mut<TsChecker>,
  pat: Ref<Pattern>,
  ty: Ty,
  isConst: boolean,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  switch (pat.kind) {
    case "ident": {
      defineValue(c, pat.name, ty, isConst);
      if (recordExports) exports.values.set(pat.name, ty);
      return;
    }
    case "default": {
      const nonUndef = stripNullish(c.arena, ty, false, true);
      const defTy = checkExpr(c, pat.value, nonUndef === TY_NEVER ? undefined : nonUndef);
      const merged =
        nonUndef === TY_NEVER ? defTy : makeUnion(c.arena, [nonUndef, defTy]);
      bindPattern(c, pat.target, merged, isConst, exports, recordExports);
      return;
    }
    case "object": {
      for (const prop of pat.props) {
        const k = propNameStr(prop.key);
        const pty =
          k !== undefined
            ? readPropertyType(c, ty, k!, prop.start, prop.end, false, false)
            : TY_ANY;
        bindPattern(c, prop.value, pty, isConst, exports, recordExports);
      }
      if (pat.rest !== undefined) {
        bindPattern(c, pat.rest!, ty, isConst, exports, recordExports);
      }
      return;
    }
    case "array": {
      const tn: Ref<TsTypeDesc> = c.arena.nodes[ty];
      let tupleTys: Ty[] = [];
      let elemTy: Ty = TY_ANY;
      if (tn.kind === "tuple") {
        for (const e of tn.elems) tupleTys.push(e.type);
      } else if (tn.kind === "array") {
        elemTy = tn.elem;
      }
      for (let i: usize = 0; i < pat.elements.length; i++) {
        const el: Ref<Pattern | undefined> = pat.elements[i];
        if (el === undefined) continue;
        const ety = i < tupleTys.length ? tupleTys[i] : elemTy;
        bindPattern(c, el!, ety, isConst, exports, recordExports);
      }
      if (pat.rest !== undefined) {
        const restTy = mkArray(c.arena, elemTy);
        bindPattern(
          c,
          pat.rest!,
          restTy,
          isConst,
          exports,
          recordExports,
        );
      }
      return;
    }
    default:
      return;
  }
}

function bindLocalPattern(
  c: Mut<TsChecker>,
  pat: Ref<Pattern>,
  ty: Ty,
  isConst: boolean,
): void {
  let ignored = newModuleExports();
  bindPattern(c, pat, ty, isConst, ignored, false);
}

function checkAssignabilityWithExcess(
  c: Mut<TsChecker>,
  srcTy: Ty,
  dstTy: Ty,
  start: usize,
  end: usize,
  msgPrefix: string,
): void {
  let seen = new Set<string>();
  if (
    !isAssignable(c.arena, srcTy, dstTy, c.options.strictNullChecks, seen)
  ) {
    const msg = `${msgPrefix}Type '${typeToString(c.arena, srcTy)}' is not assignable to type '${typeToString(c.arena, dstTy)}'.`;
    addDiag(c, "TS2322", msg, start, end);
    return;
  }
  // Excess property check for fresh object literals
  const sn = cloneTypeDesc(c.arena.nodes[srcTy]);
  const dn = cloneTypeDesc(c.arena.nodes[dstTy]);
  if (
    sn.kind === "object" &&
    sn.fresh &&
    dn.kind === "object" &&
    dn.indexVal === undefined &&
    dn.props.length > 0
  ) {
    for (const sp of sn.props) {
      if (findProp(dn.props, sp.name) === undefined) {
        const msg = `Object literal may only specify known properties, and '${sp.name}' does not exist in type '${typeToString(c.arena, dstTy)}'.`;
        addDiag(c, "TS2353", msg, start, end);
      }
    }
  }
}

function checkStmt(
  c: Mut<TsChecker>,
  raw: Ref<Stmt>,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
): void {
  if (raw.kind === "export") {
    checkStmtInner(c, raw.body, exports, recordExports, true);
    return;
  }
  checkStmtInner(c, raw, exports, recordExports, false);
}

function checkStmtInner(
  c: Mut<TsChecker>,
  s: Ref<Stmt>,
  exports: Mut<ModuleExports>,
  recordExports: boolean,
  isExport: boolean,
): void {
  if (s.kind === "declare") {
    // Ambient declaration: register any variable declarations without requiring initializers
    if (s.body.kind === "let") {
      for (const d of s.body.declarations) {
        const ty = d.type !== undefined ? resolveTypeNode(c, d.type!) : TY_ANY;
        bindPattern(
          c,
          d.target,
          ty,
          s.body.keyword === "const",
          exports,
          recordExports && isExport,
        );
      }
    }
    return;
  }

  switch (s.kind) {
    case "empty":
    case "debugger":
    case "import":
    case "importEquals":
    case "interface":
    case "typeAlias":
    case "enum":
    case "namespace":
    case "exportAsNamespace":
      return;

    case "exportDefault": {
      if (s.value !== undefined) {
        const vty = checkExpr(c, s.value!, undefined);
        if (recordExports) exports.defaultValue = vty;
      } else if (s.declaration !== undefined) {
        checkStmt(c, s.declaration!, exports, recordExports);
      }
      return;
    }

    case "exportNamed": {
      if (s.module !== undefined) {
        const resolved = resolveTsImport(c.file, s.module!, c.config);
        if (resolved !== undefined) {
          const mod = loadModuleExports(c, resolved!);
          for (const sp of s.specifiers) {
            const outName = sp.alias ?? sp.name;
            const v = mod.values.get(sp.name);
            const t = mod.types.get(sp.name);
            if (recordExports) {
              if (v !== undefined) exports.values.set(outName, v!);
              if (t !== undefined)
                exports.types.set(outName, cloneGenericDecl(t!));
            }
          }
        }
      } else if (recordExports) {
        for (const sp of s.specifiers) {
          const outName = sp.alias ?? sp.name;
          const v = lookupValue(c, sp.name);
          const t = lookupType(c, sp.name);
          if (v !== undefined) exports.values.set(outName, v!);
          if (t !== undefined)
            exports.types.set(outName, cloneGenericDecl(t!));
        }
      }
      return;
    }

    case "exportAll": {
      const resolved = resolveTsImport(c.file, s.module, c.config);
      if (resolved !== undefined && recordExports) {
        const mod = loadModuleExports(c, resolved!);
        for (const [k, v] of mod.values) exports.values.set(k, v);
        for (const [k, t] of mod.types)
          exports.types.set(k, cloneGenericDecl(t));
      }
      return;
    }

    case "exportAssign": {
      const vty = checkExpr(c, s.value, undefined);
      if (recordExports) exports.defaultValue = vty;
      return;
    }

    case "let": {
      const isConst = s.keyword === "const";
      for (const d of s.declarations) {
        const annotated =
          d.type !== undefined ? resolveTypeNode(c, d.type!) : undefined;
        let boundTy: Ty;
        if (d.init !== undefined) {
          const initTy = checkExpr(c, d.init!, annotated);
          if (annotated !== undefined) {
            checkAssignabilityWithExcess(
              c,
              initTy,
              annotated!,
              d.init!.start,
              d.init!.end,
              "",
            );
            boundTy = annotated!;
          } else {
            const unfresh = cloneUnfresh(c.arena, initTy);
            boundTy = isConst ? unfresh : widenLiteral(c.arena, unfresh);
          }
        } else {
          boundTy = annotated ?? TY_ANY;
        }
        bindPattern(
          c,
          d.target,
          boundTy,
          isConst,
          exports,
          recordExports && isExport,
        );
      }
      return;
    }

    case "expr": {
      checkExpr(c, s.expr, undefined);
      return;
    }

    case "block": {
      pushScope(c);
      checkLocalStmts(c, s.body);
      popScope(c);
      return;
    }

    case "function": {
      if (s.body === undefined) return;
      checkFunctionBody(
        c,
        s.typeParams,
        s.params,
        s.returnType,
        s.body!,
        s.async,
        undefined,
        s.start,
        s.end,
      );
      return;
    }

    case "class": {
      checkClassBody(c, s);
      return;
    }

    case "return": {
      const expected =
        c.returnStack.length > 0
          ? c.returnStack[c.returnStack.length - 1]
          : undefined;
      const inAsync =
        c.asyncStack.length > 0
          ? c.asyncStack[c.asyncStack.length - 1]
          : false;
      let target = expected;
      if (inAsync && target !== undefined) {
        const tn: Ref<TsTypeDesc> = c.arena.nodes[target!];
        if (tn.kind === "promise") target = tn.inner;
      }
      if (s.value !== undefined) {
        const vty = checkExpr(c, s.value!, target);
        if (target !== undefined && target! !== TY_VOID && target! !== TY_ANY) {
          checkAssignabilityWithExcess(
            c,
            vty,
            target!,
            s.value!.start,
            s.value!.end,
            "",
          );
        }
      } else if (
        target !== undefined &&
        target! !== TY_VOID &&
        target! !== TY_ANY &&
        target! !== TY_UNDEFINED
      ) {
        let seen = new Set<string>();
        if (
          !isAssignable(
            c.arena,
            TY_UNDEFINED,
            target!,
            c.options.strictNullChecks,
            seen,
          )
        ) {
          const msg = `Type 'undefined' is not assignable to type '${typeToString(c.arena, target!)}'.`;
          addDiag(c, "TS2322", msg, s.start, s.end);
        }
      }
      return;
    }

    case "if": {
      // Truthiness is always permitted in TypeScript conditions!
      checkExpr(c, s.cond, undefined);
      const { thenMap, elseMap } = extractNarrowings(c, s.cond);

      pushScope(c);
      applyNarrowings(c, thenMap);
      checkLocalStmts(c, s.then);
      popScope(c);

      if (s.else !== undefined) {
        pushScope(c);
        applyNarrowings(c, elseMap);
        checkLocalStmts(c, s.else!);
        popScope(c);
      }

      // Early-return narrowing: if `then` terminates, `elseMap` holds for subsequent statements!
      if (stmtsAlwaysTerminate(s.then)) {
        applyNarrowings(c, elseMap);
      } else if (s.else !== undefined && stmtsAlwaysTerminate(s.else!)) {
        applyNarrowings(c, thenMap);
      }
      return;
    }

    case "while": {
      checkExpr(c, s.cond, undefined);
      const { thenMap } = extractNarrowings(c, s.cond);
      pushScope(c);
      applyNarrowings(c, thenMap);
      checkLocalStmts(c, s.body);
      popScope(c);
      return;
    }

    case "doWhile": {
      pushScope(c);
      checkLocalStmts(c, s.body);
      popScope(c);
      checkExpr(c, s.cond, undefined);
      return;
    }

    case "for": {
      pushScope(c);
      if (s.init !== undefined) {
        let ignored = newModuleExports();
        checkStmt(c, s.init!, ignored, false);
      }
      if (s.test !== undefined) checkExpr(c, s.test!, undefined);
      if (s.update !== undefined) checkExpr(c, s.update!, undefined);
      checkLocalStmts(c, s.body);
      popScope(c);
      return;
    }

    case "forOf":
    case "forIn": {
      const rty = checkExpr(c, s.right, undefined);
      let iterTy: Ty = TY_ANY;
      if (s.kind === "forIn") {
        iterTy = TY_STRING;
      } else {
        const rn = cloneTypeDesc(c.arena.nodes[rty]);
        if (rn.kind === "array") iterTy = rn.elem;
        else if (rn.kind === "set") iterTy = rn.elem;
        else if (rn.kind === "map") {
          iterTy = mkTuple(c.arena, [
            { type: rn.key, optional: false, rest: false },
            { type: rn.val, optional: false, rest: false },
          ]);
        } else if (rty === TY_STRING) iterTy = TY_STRING;
        else if (rn.kind === "tuple") {
          let elems: Ty[] = [];
          for (const e of rn.elems) elems.push(e.type);
          iterTy = makeUnion(c.arena, elems);
        }
      }
      pushScope(c);
      if (s.left.kind === "let") {
        for (const d of s.left.declarations) {
          const bty = d.type !== undefined ? resolveTypeNode(c, d.type!) : iterTy;
          bindLocalPattern(c, d.target, bty, s.left.keyword === "const");
        }
      }
      checkLocalStmts(c, s.body);
      popScope(c);
      return;
    }

    case "switch": {
      const discTy = checkExpr(c, s.discriminant, undefined);
      const discName =
        s.discriminant.kind === "ident" ? s.discriminant.name : undefined;
      for (const cs of s.cases) {
        pushScope(c);
        if (cs.test !== undefined) {
          const testTy = checkExpr(c, cs.test!, discTy);
          if (discName !== undefined) {
            defineValue(c, discName!, testTy, false);
          } else if (
            s.discriminant.kind === "member" &&
            s.discriminant.object.kind === "ident"
          ) {
            const objName = s.discriminant.object.name;
            const objTy = lookupValue(c, objName);
            if (objTy !== undefined) {
              const narrowed = narrowByDiscriminant(
                c.arena,
                objTy!,
                s.discriminant.name,
                testTy,
                true,
                c.options.strictNullChecks,
              );
              defineValue(c, objName, narrowed, false);
            }
          }
        }
        let ignored = newModuleExports();
        checkStmts(c, cs.body, ignored, false);
        popScope(c);
      }
      return;
    }

    case "try": {
      pushScope(c);
      checkLocalStmts(c, s.block);
      popScope(c);
      if (s.handler !== undefined) {
        pushScope(c);
        if (s.param !== undefined) {
          const pty =
            s.paramType !== undefined
              ? resolveTypeNode(c, s.paramType!)
              : TY_UNKNOWN;
          bindLocalPattern(c, s.param!, pty, false);
        }
        checkLocalStmts(c, s.handler!);
        popScope(c);
      }
      if (s.finalizer !== undefined) {
        pushScope(c);
        checkLocalStmts(c, s.finalizer!);
        popScope(c);
      }
      return;
    }

    case "throw": {
      checkExpr(c, s.value, undefined);
      return;
    }

    case "labeled": {
      checkStmt(c, s.body, exports, recordExports);
      return;
    }

    case "break":
    case "continue":
    case "comptime":
    case "unsafe":
      return;
  }
}

function checkFunctionBody(
  c: Mut<TsChecker>,
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
  body: Ref<Stmt[]>,
  isAsync: boolean,
  contextualSig: Ref<TsSig | undefined>,
  fnStart: usize = 0,
  fnEnd: usize = 0,
): void {
  pushScope(c);
  const tps = resolveTypeParams(c, typeParams);
  bindTypeParamsInScope(c, tps);

  let paramIdx: usize = 0;
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") {
      if (p.type !== undefined) {
        const thisTy = resolveTypeNode(c, p.type!);
        c.thisStack.push(thisTy);
      }
      continue;
    }
    let pty: Ty;
    if (p.type !== undefined) {
      pty = resolveTypeNode(c, p.type!);
    } else if (
      contextualSig !== undefined &&
      paramIdx < contextualSig!.params.length
    ) {
      pty = contextualSig!.params[paramIdx].type;
    } else if (p.default !== undefined) {
      const defTy = checkExpr(c, p.default!, undefined);
      pty = widenLiteral(c.arena, defTy);
    } else {
      if (c.options.noImplicitAny) {
        const pname = p.pattern.kind === "ident" ? p.pattern.name : "parameter";
        addDiag(
          c,
          "TS7006",
          `Parameter '${pname}' implicitly has an 'any' type.`,
          p.start,
          p.end,
        );
      }
      pty = TY_ANY;
    }
    if (p.optional && c.options.strictNullChecks && p.default === undefined) {
      pty = makeUnion(c.arena, [pty, TY_UNDEFINED]);
    }
    bindLocalPattern(c, p.pattern, pty, false);
    paramIdx++;
  }

  let expectedRet: Ty | undefined = undefined;
  if (returnType !== undefined) {
    expectedRet = resolveTypeNode(c, returnType!);
  } else if (contextualSig !== undefined) {
    expectedRet = contextualSig!.ret;
  }

  c.returnStack.push(expectedRet);
  c.asyncStack.push(isAsync);
  checkLocalStmts(c, body);
  c.asyncStack.pop();
  c.returnStack.pop();

  // Check missing return statement when return type is non-void/non-any/non-undefined
  if (
    expectedRet !== undefined &&
    expectedRet! !== TY_VOID &&
    expectedRet! !== TY_ANY &&
    expectedRet! !== TY_UNKNOWN &&
    expectedRet! !== TY_NEVER &&
    !isAsync
  ) {
    let seen = new Set<string>();
    const acceptsUndef = isAssignable(
      c.arena,
      TY_UNDEFINED,
      expectedRet!,
      c.options.strictNullChecks,
      seen,
    );
    if (!acceptsUndef && !stmtsAlwaysTerminate(body)) {
      addDiag(
        c,
        "TS2355",
        `A function whose declared type is neither 'undefined', 'void', nor 'any' must return a value.`,
        fnStart,
        fnEnd,
      );
    }
  }

  popScope(c);
}

function checkClassBody(c: Mut<TsChecker>, s: Ref<Stmt>): void {
  if (s.kind !== "class") return;
  const instTy =
    s.name !== undefined
      ? (lookupType(c, s.name!)?.body ?? TY_ANY)
      : TY_ANY;

  // Check `implements` clauses
  for (const impl of s.implements) {
    const implTy = resolveTypeNode(c, impl);
    let seen = new Set<string>();
    if (
      !isAssignable(
        c.arena,
        instTy,
        implTy,
        c.options.strictNullChecks,
        seen,
      )
    ) {
      const msg = `Class '${s.name ?? "<anonymous>"}' incorrectly implements interface '${typeToString(c.arena, implTy)}'.`;
      addDiag(c, "TS2420", msg, impl.start, impl.end);
    }
  }

  c.thisStack.push(instTy);
  for (const m of s.members) {
    if (m.kind === "field" && m.init !== undefined) {
      const fty = m.type !== undefined ? resolveTypeNode(c, m.type!) : undefined;
      const ity = checkExpr(c, m.init!, fty);
      if (fty !== undefined) {
        checkAssignabilityWithExcess(
          c,
          ity,
          fty!,
          m.init!.start,
          m.init!.end,
          "",
        );
      }
    } else if (m.kind === "method" && m.body !== undefined) {
      checkFunctionBody(
        c,
        m.typeParams,
        m.params,
        m.returnType,
        m.body!,
        m.modifiers.includes("async"),
        undefined,
        m.start,
        m.end,
      );
    } else if (m.kind === "constructor" && m.body !== undefined) {
      checkFunctionBody(
        c,
        [],
        m.params,
        undefined,
        m.body!,
        false,
        undefined,
        m.start,
        m.end,
      );
    } else if (m.kind === "get" && m.body !== undefined) {
      checkFunctionBody(
        c,
        [],
        [],
        m.returnType,
        m.body!,
        false,
        undefined,
        m.start,
        m.end,
      );
    } else if (m.kind === "set" && m.body !== undefined) {
      checkFunctionBody(
        c,
        [],
        m.params,
        undefined,
        m.body!,
        false,
        undefined,
        m.start,
        m.end,
      );
    }
  }
  c.thisStack.pop();
}

// ============================================================================
// Control-Flow Narrowing Extraction
// ============================================================================

function applyNarrowings(c: Mut<TsChecker>, map: Ref<NarrowingMap>): void {
  for (const [name, ty] of map) {
    const isConst = isConstBinding(c, name);
    defineValue(c, name, ty, isConst);
  }
}

function memberPathOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member" && !e.optional) {
    const base = memberPathOf(e.object);
    if (base !== undefined) return `${base!}.${e.name}`;
  }
  return undefined;
}

function extractNarrowings(
  c: Mut<TsChecker>,
  cond: Ref<Expr>,
): { thenMap: NarrowingMap; elseMap: NarrowingMap } {
  let thenMap: NarrowingMap = new Map<string, Ty>();
  let elseMap: NarrowingMap = new Map<string, Ty>();

  // `if (x)` or `if (x.prop)` truthiness narrowing
  if (cond.kind === "ident") {
    const ty = lookupValue(c, cond.name);
    if (ty !== undefined) {
      thenMap.set(cond.name, narrowTruthy(c.arena, ty!));
      elseMap.set(cond.name, narrowFalsy(c.arena, ty!));
    }
    return { thenMap, elseMap };
  }
  if (cond.kind === "member" && !cond.optional) {
    const mpath = memberPathOf(cond);
    if (mpath !== undefined) {
      const ty = checkExpr(c, cond, undefined);
      thenMap.set(mpath!, narrowTruthy(c.arena, ty));
      elseMap.set(mpath!, narrowFalsy(c.arena, ty));
    }
    return { thenMap, elseMap };
  }

  // `if (!cond)` swaps then/else
  if (cond.kind === "unary" && cond.op === "!") {
    const inner = extractNarrowings(c, cond.operand);
    return { thenMap: inner.elseMap, elseMap: inner.thenMap };
  }

  // `if (a && b)`
  if (cond.kind === "binary" && cond.op === "&&") {
    const left = extractNarrowings(c, cond.left);
    pushScope(c);
    applyNarrowings(c, left.thenMap);
    const right = extractNarrowings(c, cond.right);
    popScope(c);
    for (const [k, v] of left.thenMap) thenMap.set(k, v);
    for (const [k, v] of right.thenMap) thenMap.set(k, v);
    return { thenMap, elseMap };
  }

  // `if (a || b)`
  if (cond.kind === "binary" && cond.op === "||") {
    const left = extractNarrowings(c, cond.left);
    pushScope(c);
    applyNarrowings(c, left.elseMap);
    const right = extractNarrowings(c, cond.right);
    popScope(c);
    for (const [k, v] of left.elseMap) elseMap.set(k, v);
    for (const [k, v] of right.elseMap) elseMap.set(k, v);
    return { thenMap, elseMap };
  }

  // `Array.isArray(x)`
  if (
    cond.kind === "call" &&
    cond.callee.kind === "member" &&
    cond.callee.object.kind === "ident" &&
    cond.callee.object.name === "Array" &&
    cond.callee.name === "isArray" &&
    cond.args.length === 1
  ) {
    const arg0: Ref<Expr> = cond.args[0];
    if (arg0.kind === "ident") {
      const name = arg0.name;
      const ty = lookupValue(c, name);
      if (ty !== undefined) {
        thenMap.set(name, narrowByArray(c.arena, ty!, true));
        elseMap.set(name, narrowByArray(c.arena, ty!, false));
      }
      return { thenMap, elseMap };
    }
  }

  if (cond.kind !== "binary") return { thenMap, elseMap };

  // `"prop" in x`
  if (
    cond.op === "in" &&
    cond.left.kind === "string" &&
    cond.right.kind === "ident"
  ) {
    const name = cond.right.name;
    const ty = lookupValue(c, name);
    if (ty !== undefined) {
      thenMap.set(name, narrowByIn(c.arena, ty!, cond.left.value, true));
      elseMap.set(name, narrowByIn(c.arena, ty!, cond.left.value, false));
    }
    return { thenMap, elseMap };
  }

  // `x instanceof Foo`
  if (
    cond.op === "instanceof" &&
    cond.left.kind === "ident" &&
    cond.right.kind === "ident"
  ) {
    const name = cond.left.name;
    const cls = lookupType(c, cond.right.name);
    const ty = lookupValue(c, name);
    if (cls !== undefined && ty !== undefined) {
      thenMap.set(name, cls!.body);
      const tn: Ref<TsTypeDesc> = c.arena.nodes[ty!];
      if (tn.kind === "union") {
        let kept: Ty[] = [];
        for (const m of tn.members) {
          if (m !== cls!.body) kept.push(m);
        }
        elseMap.set(name, makeUnion(c.arena, kept));
      }
    }
    return { thenMap, elseMap };
  }

  // Equality / inequality narrowing
  const isEq = cond.op === "===" || cond.op === "==";
  const isNeq = cond.op === "!==" || cond.op === "!=";
  const isLoose = cond.op === "==" || cond.op === "!=";
  if (!isEq && !isNeq) return { thenMap, elseMap };

  // `typeof x === "string"` or `"string" === typeof x`
  const typeofSide = extractTypeofCompare(cond.left, cond.right);
  if (typeofSide !== undefined) {
    const name = typeofSide!.name;
    const tag = typeofSide!.tag;
    const ty = lookupValue(c, name);
    if (ty !== undefined) {
      const pos = narrowTypeof(c.arena, ty!, tag, true);
      const neg = narrowTypeof(c.arena, ty!, tag, false);
      thenMap.set(name, isEq ? pos : neg);
      elseMap.set(name, isEq ? neg : pos);
    }
    return { thenMap, elseMap };
  }

  // `x === null`, `x !== undefined`, `x != null`, `x === "literal"`
  const leftTarget =
    (cond.left.kind === "ident" || cond.left.kind === "member") &&
    isCompareLiteral(cond.right);
  const rightTarget =
    !leftTarget &&
    (cond.right.kind === "ident" || cond.right.kind === "member") &&
    isCompareLiteral(cond.left);
  if (leftTarget || rightTarget) {
    const target: Ref<Expr> = leftTarget ? cond.left : cond.right;
    const litExpr: Ref<Expr> = leftTarget ? cond.right : cond.left;
    if (target.kind === "ident") {
      const ty = lookupValue(c, target.name);
      if (ty !== undefined) {
        if (
          litExpr.kind === "null" ||
          (litExpr.kind === "ident" && litExpr.name === "undefined")
        ) {
          const isNull = litExpr.kind === "null";
          const pos = isLoose
            ? makeUnion(c.arena, [TY_NULL, TY_UNDEFINED])
            : isNull
              ? TY_NULL
              : TY_UNDEFINED;
          const neg = stripNullish(
            c.arena,
            ty!,
            isLoose || isNull,
            isLoose || !isNull,
          );
          thenMap.set(target.name, isEq ? pos : neg);
          elseMap.set(target.name, isEq ? neg : pos);
        } else {
          const litTy = literalExprType(c.arena, litExpr);
          if (litTy !== undefined) {
            const neg = excludeLiteral(c.arena, ty!, litTy!);
            thenMap.set(target.name, isEq ? litTy! : neg);
            elseMap.set(target.name, isEq ? neg : litTy!);
          }
        }
      }
    } else if (target.kind === "member" && target.object.kind === "ident") {
      // Discriminated union: `shape.kind === "circle"`
      const objName = target.object.name;
      const objTy = lookupValue(c, objName);
      const litTy = literalExprType(c.arena, litExpr);
      if (objTy !== undefined && litTy !== undefined) {
        const pos = narrowByDiscriminant(
          c.arena,
          objTy!,
          target.name,
          litTy!,
          true,
          c.options.strictNullChecks,
        );
        const neg = narrowByDiscriminant(
          c.arena,
          objTy!,
          target.name,
          litTy!,
          false,
          c.options.strictNullChecks,
        );
        thenMap.set(objName, isEq ? pos : neg);
        elseMap.set(objName, isEq ? neg : pos);
      }
    }
  }

  return { thenMap, elseMap };
}

function extractTypeofCompare(
  left: Ref<Expr>,
  right: Ref<Expr>,
): { name: string; tag: string } | undefined {
  if (
    left.kind === "unary" &&
    left.op === "typeof" &&
    left.operand.kind === "ident" &&
    right.kind === "string"
  ) {
    return { name: left.operand.name, tag: right.value };
  }
  if (
    right.kind === "unary" &&
    right.op === "typeof" &&
    right.operand.kind === "ident" &&
    left.kind === "string"
  ) {
    return { name: right.operand.name, tag: left.value };
  }
  return undefined;
}

function isCompareLiteral(e: Ref<Expr>): boolean {
  return (
    e.kind === "null" ||
    e.kind === "string" ||
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "bool" ||
    (e.kind === "ident" && e.name === "undefined")
  );
}

function literalExprType(arena: Mut<TypeArena>, e: Ref<Expr>): Ty | undefined {
  if (e.kind === "null") return TY_NULL;
  if (e.kind === "ident" && e.name === "undefined") return TY_UNDEFINED;
  if (e.kind === "string") return mkLitStr(arena, e.value);
  if (e.kind === "int")
    return mkLitNum(arena, Number(`${e.value}`) ?? 0.0, `${e.value}`);
  if (e.kind === "float") return mkLitNum(arena, e.value, `${e.value}`);
  if (e.kind === "bool") return mkLitBool(arena, e.value);
  return undefined;
}

function excludeLiteral(arena: Mut<TypeArena>, ty: Ty, lit: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "union") return ty;
  let kept: Ty[] = [];
  for (const m of n.members) {
    if (!sameTypeShallow(arena, m, lit)) kept.push(m);
  }
  return makeUnion(arena, kept);
}

// ============================================================================
// Expression Type Checking
// ============================================================================

function checkExpr(
  c: Mut<TsChecker>,
  e: Ref<Expr>,
  contextual?: Ty,
): Ty {
  switch (e.kind) {
    case "int":
      return mkLitNum(c.arena, Number(`${e.value}`) ?? 0.0, `${e.value}`);
    case "float":
      return mkLitNum(c.arena, e.value, `${e.value}`);
    case "bigint":
      return TY_BIGINT;
    case "bool":
      return mkLitBool(c.arena, e.value);
    case "string":
      return mkLitStr(c.arena, e.value);
    case "null":
      return TY_NULL;
    case "regex": {
      const reg = lookupType(c, "RegExp");
      return reg !== undefined ? reg!.body : TY_ANY;
    }
    case "template": {
      for (const ex of e.exprs) checkExpr(c, ex, undefined);
      return TY_STRING;
    }
    case "tagged": {
      checkExpr(c, e.tag, undefined);
      checkExpr(c, e.template, undefined);
      return TY_ANY;
    }
    case "this": {
      return c.thisStack.length > 0
        ? c.thisStack[c.thisStack.length - 1]
        : TY_ANY;
    }
    case "super":
      return TY_ANY;

    case "ident": {
      const hit = lookupValue(c, e.name);
      if (hit === undefined) {
        addDiag(
          c,
          "TS2304",
          `Cannot find name '${e.name}'.`,
          e.start,
          e.end,
        );
        return TY_ANY;
      }
      return hit!;
    }

    case "array": {
      // Check if contextual type is a tuple
      let ctxTuple: TsTupleElem[] | undefined = undefined;
      let ctxElem: Ty | undefined = undefined;
      if (contextual !== undefined) {
        const cn: Ref<TsTypeDesc> = c.arena.nodes[contextual!];
        if (cn.kind === "tuple") {
          let copy: TsTupleElem[] = [];
          for (const te of cn.elems) copy.push(cloneTupleElem(te));
          ctxTuple = copy;
        } else if (cn.kind === "array") {
          ctxElem = cn.elem;
        }
      }
      if (ctxTuple !== undefined) {
        let outElems: TsTupleElem[] = [];
        for (let i: usize = 0; i < e.elements.length; i++) {
          const el: Ref<Expr | undefined> = e.elements[i];
          if (el === undefined) {
            outElems.push({
              type: TY_UNDEFINED,
              optional: false,
              rest: false,
            });
            continue;
          }
          const expected =
            i < ctxTuple!.length ? ctxTuple![i].type : undefined;
          const ety = checkExpr(c, el!, expected);
          outElems.push({ type: ety, optional: false, rest: false });
        }
        return mkTuple(c.arena, outElems);
      }
      let elemTypes: Ty[] = [];
      for (const el of e.elements) {
        if (el === undefined) continue;
        const elExpr: Ref<Expr> = el!;
        if (elExpr.kind === "spread") {
          const sty = checkExpr(c, elExpr.value, undefined);
          elemTypes.push(arrayElemOf(c.arena, sty));
        } else {
          const ety = checkExpr(c, elExpr, ctxElem);
          elemTypes.push(ctxElem !== undefined ? ety : widenLiteral(c.arena, ety));
        }
      }
      const elem =
        elemTypes.length === 0
          ? ctxElem ?? TY_NEVER
          : makeUnion(c.arena, elemTypes);
      return mkArray(c.arena, elem);
    }

    case "object": {
      let ctxProps = new Map<string, Ty>();
      if (contextual !== undefined) {
        const cn: Ref<TsTypeDesc> = c.arena.nodes[contextual!];
        if (cn.kind === "object") {
          for (const p of cn.props) ctxProps.set(p.name, p.type);
        }
      }
      let propsMap = new Map<string, TsProp>();
      let order: string[] = [];
      for (const p of e.props) {
        if (p.kind === "property") {
          const pname = propNameStr(p.key);
          const ctxP = pname !== undefined ? ctxProps.get(pname!) : undefined;
          const vty = checkExpr(c, p.value, ctxP);
          if (pname !== undefined) {
            if (!propsMap.has(pname!)) order.push(pname!);
            propsMap.set(pname!, {
              name: pname!,
              type: ctxP !== undefined ? vty : widenLiteral(c.arena, vty),
              optional: false,
              readonly: false,
            });
          }
        } else if (p.kind === "shorthand") {
          const vty = lookupValue(c, p.name);
          if (vty === undefined) {
            addDiag(
              c,
              "TS2304",
              `Cannot find name '${p.name}'.`,
              p.start,
              p.end,
            );
          }
          if (!propsMap.has(p.name)) order.push(p.name);
          propsMap.set(p.name, {
            name: p.name,
            type: vty ?? TY_ANY,
            optional: false,
            readonly: false,
          });
        } else if (p.kind === "spread") {
          const sty = checkExpr(c, p.value, undefined);
          const sn: Ref<TsTypeDesc> = c.arena.nodes[sty];
          if (sn.kind === "object") {
            let copied: TsProp[] = [];
            for (const sp of sn.props) copied.push(cloneProp(sp));
            for (const sp of copied) {
              if (!propsMap.has(sp.name)) order.push(sp.name);
              propsMap.set(sp.name, cloneProp(sp));
            }
          }
        } else if (p.kind === "method") {
          const mname = propNameStr(p.key);
          pushScope(c);
          const tps = resolveTypeParams(c, p.typeParams);
          bindTypeParamsInScope(c, tps);
          const ps = resolveParams(c, p.params);
          const ret =
            p.returnType !== undefined
              ? resolveTypeNode(c, p.returnType!)
              : TY_ANY;
          popScope(c);
          checkFunctionBody(
            c,
            p.typeParams,
            p.params,
            p.returnType,
            p.body,
            p.async,
            undefined,
            p.start,
            p.end,
          );
          if (mname !== undefined) {
            if (!propsMap.has(mname!)) order.push(mname!);
            propsMap.set(mname!, {
              name: mname!,
              type: mkFunc(c.arena, { typeParams: tps, params: ps, ret }),
              optional: false,
              readonly: false,
            });
          }
        } else if (p.kind === "get") {
          const gname = propNameStr(p.key);
          const rty =
            p.returnType !== undefined
              ? resolveTypeNode(c, p.returnType!)
              : TY_ANY;
          if (gname !== undefined) {
            if (!propsMap.has(gname!)) order.push(gname!);
            propsMap.set(gname!, {
              name: gname!,
              type: rty,
              optional: false,
              readonly: true,
            });
          }
        }
      }
      let props: TsProp[] = [];
      for (const k of order) {
        const p = propsMap.get(k);
        if (p !== undefined) props.push(cloneProp(p));
      }
      return mkObject(
        c.arena,
        props,
        undefined,
        undefined,
        undefined,
        false,
        [],
        [],
        true,
      );
    }

    case "arrow": {
      let ctxSig: TsSig | undefined = undefined;
      if (contextual !== undefined) {
        const cn: Ref<TsTypeDesc> = c.arena.nodes[contextual!];
        if (cn.kind === "func") ctxSig = cloneSig(cn.sig);
      }
      pushScope(c);
      const tps = resolveTypeParams(c, e.typeParams);
      bindTypeParamsInScope(c, tps);
      let ps: TsParamDef[] = [];
      for (let i: usize = 0; i < e.params.length; i++) {
        const p: Ref<Param> = e.params[i];
        const pname = p.pattern.kind === "ident" ? p.pattern.name : "_param";
        let pty: Ty;
        if (p.type !== undefined) {
          pty = resolveTypeNode(c, p.type!);
        } else if (ctxSig !== undefined && i < ctxSig!.params.length) {
          pty = ctxSig!.params[i].type;
        } else if (p.default !== undefined) {
          const defTy = checkExpr(c, p.default!, undefined);
          pty = widenLiteral(c.arena, defTy);
        } else {
          if (c.options.noImplicitAny) {
            addDiag(
              c,
              "TS7006",
              `Parameter '${pname}' implicitly has an 'any' type.`,
              p.start,
              p.end,
            );
          }
          pty = TY_ANY;
        }
        ps.push({
          name: pname,
          type: pty,
          optional: p.optional || p.default !== undefined,
          rest: p.rest,
        });
        bindLocalPattern(c, p.pattern, pty, false);
      }

      const explicitRet =
        e.returnType !== undefined ? resolveTypeNode(c, e.returnType!) : undefined;
      const expectedRet =
        explicitRet ?? (ctxSig !== undefined ? ctxSig!.ret : undefined);
      let actualRet: Ty;
      if (Array.isArray(e.body)) {
        c.returnStack.push(expectedRet);
        c.asyncStack.push(e.async);
        checkLocalStmts(c, e.body);
        c.asyncStack.pop();
        c.returnStack.pop();
        actualRet = expectedRet ?? TY_VOID;
      } else {
        const bodyTy = checkExpr(c, e.body, expectedRet);
        if (
          explicitRet !== undefined &&
          explicitRet! !== TY_VOID &&
          explicitRet! !== TY_ANY
        ) {
          checkAssignabilityWithExcess(
            c,
            bodyTy,
            explicitRet!,
            e.body.start,
            e.body.end,
            "",
          );
        }
        actualRet = explicitRet ?? widenLiteral(c.arena, bodyTy);
      }
      popScope(c);
      return mkFunc(c.arena, { typeParams: tps, params: ps, ret: actualRet });
    }

    case "function": {
      let ctxSig: TsSig | undefined = undefined;
      if (contextual !== undefined) {
        const cn: Ref<TsTypeDesc> = c.arena.nodes[contextual!];
        if (cn.kind === "func") ctxSig = cloneSig(cn.sig);
      }
      pushScope(c);
      const tps = resolveTypeParams(c, e.typeParams);
      bindTypeParamsInScope(c, tps);
      const ps = resolveParams(c, e.params);
      const ret =
        e.returnType !== undefined
          ? resolveTypeNode(c, e.returnType!)
          : TY_ANY;
      popScope(c);
      checkFunctionBody(
        c,
        e.typeParams,
        e.params,
        e.returnType,
        e.body,
        e.async,
        ctxSig,
        e.start,
        e.end,
      );
      return mkFunc(c.arena, { typeParams: tps, params: ps, ret });
    }

    case "member": {
      if (!e.optional) {
        const mpath = memberPathOf(e);
        if (mpath !== undefined) {
          const narrowed = lookupValue(c, mpath!);
          if (narrowed !== undefined) return narrowed!;
        }
      }
      const objTy = checkExpr(c, e.object, undefined);
      return readPropertyType(
        c,
        objTy,
        e.name,
        e.start,
        e.end,
        e.optional,
        false,
      );
    }

    case "index": {
      const objTy = checkExpr(c, e.object, undefined);
      const idxTy = checkExpr(c, e.index, undefined);
      if (objTy === TY_ANY) return TY_ANY;
      if (c.options.strictNullChecks && !e.optional) {
        const nullish = containsNullish(c.arena, objTy);
        if (nullish.hasNull || nullish.hasUndefined) {
          emitNullishDiag(c, nullish.hasNull, nullish.hasUndefined, e.object.start, e.object.end);
        }
      }
      const base = stripNullish(c.arena, objTy, true, true);
      const res = evalIndexedAccess(
        c.arena,
        base,
        idxTy,
        c.options.strictNullChecks,
      );
      return e.optional ? makeUnion(c.arena, [res, TY_UNDEFINED]) : res;
    }

    case "call": {
      const calleeTy = checkExpr(c, e.callee, undefined);
      return checkCallExpr(c, calleeTy, e.typeArgs, e.args, e.optional, e.start, e.end);
    }

    case "new": {
      const calleeTy = checkExpr(c, e.callee, undefined);
      const emptyArgs: Expr[] = [];
      const args: Ref<Expr[]> = e.args !== undefined ? e.args! : emptyArgs;
      if (calleeTy === TY_ANY) {
        for (const a of args) checkExpr(c, a, undefined);
        return TY_ANY;
      }
      const cn: Ref<TsTypeDesc> = c.arena.nodes[calleeTy];
      if (cn.kind === "object" && cn.constructSigs.length > 0) {
        const sig = cloneSig(cn.constructSigs[0]);
        return checkCallWithSig(c, sig, e.typeArgs, args, e.start, e.end);
      }
      for (const a of args) checkExpr(c, a, undefined);
      const msg = `This expression is not constructable. Type '${typeToString(c.arena, calleeTy)}' has no construct signatures.`;
      addDiag(c, "TS2351", msg, e.start, e.end);
      return TY_ANY;
    }

    case "unary": {
      const opTy = checkExpr(c, e.operand, undefined);
      if (e.op === "!") return TY_BOOLEAN;
      if (e.op === "typeof") return TY_STRING;
      if (e.op === "void") return TY_VOID;
      if (e.op === "delete") return TY_BOOLEAN;
      if (e.op === "await") {
        const on: Ref<TsTypeDesc> = c.arena.nodes[opTy];
        return on.kind === "promise" ? on.inner : opTy;
      }
      if (e.op === "-" || e.op === "+" || e.op === "~") {
        if (opTy === TY_ANY) return TY_ANY;
        return TY_NUMBER;
      }
      return TY_ANY;
    }

    case "update": {
      const opTy = checkExpr(c, e.operand, undefined);
      if (opTy !== TY_ANY && opTy !== TY_NUMBER && c.arena.nodes[opTy].kind !== "litNum") {
        addDiag(
          c,
          "TS2356",
          `An arithmetic operand must be of type 'any', 'number', 'bigint' or an enum type.`,
          e.operand.start,
          e.operand.end,
        );
      }
      return TY_NUMBER;
    }

    case "binary": {
      if (e.op === "&&") {
        const lt = checkExpr(c, e.left, undefined);
        const { thenMap } = extractNarrowings(c, e.left);
        pushScope(c);
        applyNarrowings(c, thenMap);
        const rt = checkExpr(c, e.right, contextual);
        popScope(c);
        if (lt === TY_ANY) return TY_ANY;
        return rt;
      }
      if (e.op === "||") {
        const lt = checkExpr(c, e.left, undefined);
        const { elseMap } = extractNarrowings(c, e.left);
        pushScope(c);
        applyNarrowings(c, elseMap);
        const rt = checkExpr(c, e.right, contextual);
        popScope(c);
        const truthyLeft = narrowTruthy(c.arena, lt);
        return truthyLeft === TY_NEVER ? rt : makeUnion(c.arena, [truthyLeft, rt]);
      }
      if (e.op === "??") {
        const lt = checkExpr(c, e.left, undefined);
        const rt = checkExpr(c, e.right, contextual);
        const nonNull = stripNullish(c.arena, lt, true, true);
        return nonNull === TY_NEVER ? rt : makeUnion(c.arena, [nonNull, rt]);
      }

      const lt = checkExpr(c, e.left, undefined);
      const rt = checkExpr(c, e.right, undefined);

      if (
        e.op === "===" ||
        e.op === "!==" ||
        e.op === "==" ||
        e.op === "!=" ||
        e.op === "<" ||
        e.op === "<=" ||
        e.op === ">" ||
        e.op === ">=" ||
        e.op === "in" ||
        e.op === "instanceof"
      ) {
        return TY_BOOLEAN;
      }

      if (e.op === "+") {
        if (lt === TY_ANY || rt === TY_ANY) return TY_ANY;
        const lw = widenLiteral(c.arena, lt);
        const rw = widenLiteral(c.arena, rt);
        if (lw === TY_STRING || rw === TY_STRING) return TY_STRING;
        if (lw === TY_NUMBER && rw === TY_NUMBER) return TY_NUMBER;
        if (lw === TY_BIGINT && rw === TY_BIGINT) return TY_BIGINT;
        const msg = `Operator '+' cannot be applied to types '${typeToString(c.arena, lt)}' and '${typeToString(c.arena, rt)}'.`;
        addDiag(c, "TS2365", msg, e.start, e.end);
        return TY_ANY;
      }

      // Arithmetic / bitwise operators
      if (lt === TY_ANY || rt === TY_ANY) return TY_NUMBER;
      const lw = widenLiteral(c.arena, lt);
      const rw = widenLiteral(c.arena, rt);
      if (lw === TY_BIGINT && rw === TY_BIGINT) return TY_BIGINT;
      const lOk = lw === TY_NUMBER || c.arena.nodes[lw].kind === "enum";
      const rOk = rw === TY_NUMBER || c.arena.nodes[rw].kind === "enum";
      if (!lOk || !rOk) {
        const msg = `Operator '${e.op}' cannot be applied to types '${typeToString(c.arena, lt)}' and '${typeToString(c.arena, rt)}'.`;
        addDiag(c, "TS2365", msg, e.start, e.end);
      }
      return TY_NUMBER;
    }

    case "conditional": {
      checkExpr(c, e.cond, undefined);
      const { thenMap, elseMap } = extractNarrowings(c, e.cond);
      pushScope(c);
      applyNarrowings(c, thenMap);
      const tTy = checkExpr(c, e.then, contextual);
      popScope(c);
      pushScope(c);
      applyNarrowings(c, elseMap);
      const eTy = checkExpr(c, e.else, contextual);
      popScope(c);
      return makeUnion(c.arena, [tTy, eTy]);
    }

    case "assign": {
      const targetTy = checkAssignTarget(c, e.target);
      const valTy = checkExpr(c, e.value, targetTy);
      if (e.op === "=") {
        checkAssignabilityWithExcess(
          c,
          valTy,
          targetTy,
          e.value.start,
          e.value.end,
          "",
        );
      }
      return valTy;
    }

    case "destructure": {
      return checkExpr(c, e.value, undefined);
    }

    case "as": {
      checkExpr(c, e.expr, undefined);
      if (e.type.kind === "ref" && e.type.name === "const") {
        return checkExpr(c, e.expr, undefined);
      }
      return resolveTypeNode(c, e.type);
    }

    case "assertion": {
      checkExpr(c, e.expr, undefined);
      return resolveTypeNode(c, e.type);
    }

    case "satisfies": {
      const targetTy = resolveTypeNode(c, e.type);
      const exprTy = checkExpr(c, e.expr, targetTy);
      checkAssignabilityWithExcess(
        c,
        exprTy,
        targetTy,
        e.expr.start,
        e.expr.end,
        "",
      );
      return exprTy;
    }

    case "nonNull": {
      const inner = checkExpr(c, e.expr, undefined);
      return stripNullish(c.arena, inner, true, true);
    }

    case "sequence": {
      let last: Ty = TY_UNDEFINED;
      for (const ex of e.exprs) last = checkExpr(c, ex, undefined);
      return last;
    }

    case "spread":
      return checkExpr(c, e.value, undefined);

    case "throw": {
      checkExpr(c, e.value, undefined);
      return TY_NEVER;
    }

    case "yield": {
      if (e.value !== undefined) checkExpr(c, e.value!, undefined);
      return TY_ANY;
    }

    case "instantiation":
      return checkExpr(c, e.expr, undefined);

    default:
      return TY_ANY;
  }
}

function checkAssignTarget(c: Mut<TsChecker>, target: Ref<Expr>): Ty {
  if (target.kind === "ident") {
    if (isConstBinding(c, target.name)) {
      addDiag(
        c,
        "TS2588",
        `Cannot assign to '${target.name}' because it is a constant.`,
        target.start,
        target.end,
      );
    }
    const hit = lookupValue(c, target.name);
    if (hit === undefined) {
      addDiag(
        c,
        "TS2304",
        `Cannot find name '${target.name}'.`,
        target.start,
        target.end,
      );
      return TY_ANY;
    }
    return hit!;
  }
  if (target.kind === "member") {
    const objTy = checkExpr(c, target.object, undefined);
    const base = stripNullish(c.arena, objTy, true, true);
    const bn: Ref<TsTypeDesc> = c.arena.nodes[base];
    if (bn.kind === "object") {
      const p = findProp(bn.props, target.name);
      if (p !== undefined && p!.readonly) {
        addDiag(
          c,
          "TS2540",
          `Cannot assign to '${target.name}' because it is a read-only property.`,
          target.start,
          target.end,
        );
      }
    }
    return readPropertyType(
      c,
      objTy,
      target.name,
      target.start,
      target.end,
      false,
      false,
    );
  }
  if (target.kind === "index") {
    const objTy = checkExpr(c, target.object, undefined);
    const idxTy = checkExpr(c, target.index, undefined);
    const base = stripNullish(c.arena, objTy, true, true);
    const bn: Ref<TsTypeDesc> = c.arena.nodes[base];
    if (
      (bn.kind === "array" && bn.readonly) ||
      (bn.kind === "tuple" && bn.readonly) ||
      (bn.kind === "object" && bn.indexReadonly)
    ) {
      const msg = `Index signature in type '${typeToString(c.arena, base)}' only permits reading.`;
      addDiag(c, "TS2542", msg, target.start, target.end);
    }
    return evalIndexedAccess(c.arena, base, idxTy, c.options.strictNullChecks);
  }
  return checkExpr(c, target, undefined);
}

function emitNullishDiag(
  c: Mut<TsChecker>,
  hasNull: boolean,
  hasUndefined: boolean,
  start: usize,
  end: usize,
): void {
  if (hasNull && hasUndefined) {
    addDiag(
      c,
      "TS2533",
      "Object is possibly 'null' or 'undefined'.",
      start,
      end,
    );
  } else if (hasNull) {
    addDiag(c, "TS2531", "Object is possibly 'null'.", start, end);
  } else if (hasUndefined) {
    addDiag(c, "TS2532", "Object is possibly 'undefined'.", start, end);
  }
}

function readPropertyType(
  c: Mut<TsChecker>,
  objTy: Ty,
  propName: string,
  start: usize,
  end: usize,
  optional: boolean,
  silent: boolean,
): Ty {
  if (objTy === TY_ANY) return TY_ANY;
  if (objTy === TY_NEVER) return TY_NEVER;
  if (objTy === TY_UNKNOWN) {
    if (!silent) {
      addDiag(c, "TS18046", "Value is of type 'unknown'.", start, end);
    }
    return TY_ANY;
  }

  const nullish = containsNullish(c.arena, objTy);
  if (
    c.options.strictNullChecks &&
    !optional &&
    (nullish.hasNull || nullish.hasUndefined)
  ) {
    if (!silent) emitNullishDiag(c, nullish.hasNull, nullish.hasUndefined, start, end);
  }

  const base = stripNullish(c.arena, objTy, true, true);
  if (base === TY_NEVER) return TY_UNDEFINED;

  const res = readPropertyOnNonNull(c, base, propName, start, end, silent);
  if (optional && (nullish.hasNull || nullish.hasUndefined)) {
    return makeUnion(c.arena, [res, TY_UNDEFINED]);
  }
  return res;
}

function readPropertyOnNonNull(
  c: Mut<TsChecker>,
  ty: Ty,
  propName: string,
  start: usize,
  end: usize,
  silent: boolean,
): Ty {
  if (ty === TY_ANY) return TY_ANY;
  const n = cloneTypeDesc(c.arena.nodes[ty]);

  if (n.kind === "union") {
    let results: Ty[] = [];
    for (const m of n.members) {
      results.push(readPropertyOnNonNull(c, m, propName, start, end, silent));
    }
    return makeUnion(c.arena, results);
  }

  if (n.kind === "typeParam") {
    if (n.constraint !== undefined) {
      return readPropertyOnNonNull(
        c,
        n.constraint!,
        propName,
        start,
        end,
        silent,
      );
    }
  }

  if (n.kind === "object") {
    const p = findProp(n.props, propName);
    if (p !== undefined) {
      if (p!.optional && c.options.strictNullChecks) {
        return makeUnion(c.arena, [p!.type, TY_UNDEFINED]);
      }
      return p!.type;
    }
    if (n.indexVal !== undefined) return n.indexVal!;
    if (propName === "toString") {
      return mkFunc(c.arena, { typeParams: [], params: [], ret: TY_STRING });
    }
    if (!silent) {
      const msg = `Property '${propName}' does not exist on type '${typeToString(c.arena, ty)}'.`;
      addDiag(c, "TS2339", msg, start, end);
    }
    return TY_ANY;
  }

  // Built-in string methods/properties
  if (ty === TY_STRING || n.kind === "litStr") {
    const sm = builtinStringMember(c.arena, propName);
    if (sm !== undefined) return sm!;
  }

  // Built-in number methods
  if (ty === TY_NUMBER || n.kind === "litNum") {
    if (
      propName === "toFixed" ||
      propName === "toString" ||
      propName === "toPrecision" ||
      propName === "toExponential"
    ) {
      return mkFunc(c.arena, {
        typeParams: [],
        params: [{ name: "n", type: TY_NUMBER, optional: true, rest: false }],
        ret: TY_STRING,
      });
    }
  }

  // Built-in boolean methods
  if (ty === TY_BOOLEAN || n.kind === "litBool") {
    if (propName === "toString" || propName === "valueOf") {
      return mkFunc(c.arena, {
        typeParams: [],
        params: [],
        ret: propName === "toString" ? TY_STRING : TY_BOOLEAN,
      });
    }
  }

  // Built-in array / tuple methods
  if (n.kind === "array" || n.kind === "tuple") {
    const elem =
      n.kind === "array"
        ? n.elem
        : tupleElementUnion(c.arena, ty);
    const ro = n.readonly;
    const am = builtinArrayMember(c.arena, elem, ro, propName);
    if (am !== undefined) return am!;
  }

  // Built-in Map / Set / Promise methods
  if (n.kind === "map") {
    const mm = builtinMapMember(c.arena, n.key, n.val, propName);
    if (mm !== undefined) return mm!;
  }
  if (n.kind === "set") {
    const sm = builtinSetMember(c.arena, n.elem, propName);
    if (sm !== undefined) return sm!;
  }
  if (n.kind === "promise") {
    if (propName === "then" || propName === "catch" || propName === "finally") {
      const anyArr = mkArray(c.arena, TY_ANY);
      const promAny = allocTy(c.arena, { kind: "promise", inner: TY_ANY });
      return mkFunc(c.arena, {
        typeParams: [],
        params: [
          {
            name: "args",
            type: anyArr,
            optional: false,
            rest: true,
          },
        ],
        ret: promAny,
      });
    }
  }

  if (!silent) {
    const msg = `Property '${propName}' does not exist on type '${typeToString(c.arena, ty)}'.`;
    addDiag(c, "TS2339", msg, start, end);
  }
  return TY_ANY;
}

function tupleElementUnion(arena: Mut<TypeArena>, ty: Ty): Ty {
  const n: Ref<TsTypeDesc> = arena.nodes[ty];
  if (n.kind !== "tuple") return TY_ANY;
  let elems: Ty[] = [];
  for (const e of n.elems) elems.push(e.type);
  return makeUnion(arena, elems);
}

function builtinStringMember(arena: Mut<TypeArena>, prop: string): Ty | undefined {
  if (prop === "length") return TY_NUMBER;
  const anyRest: TsParamDef = {
    name: "args",
    type: mkArray(arena, TY_ANY),
    optional: false,
    rest: true,
  };
  if (
    prop === "toUpperCase" ||
    prop === "toLowerCase" ||
    prop === "trim" ||
    prop === "trimStart" ||
    prop === "trimEnd" ||
    prop === "slice" ||
    prop === "substring" ||
    prop === "replace" ||
    prop === "replaceAll" ||
    prop === "repeat" ||
    prop === "padStart" ||
    prop === "padEnd" ||
    prop === "charAt" ||
    prop === "concat" ||
    prop === "toString"
  ) {
    return mkFunc(arena, { typeParams: [], params: [anyRest], ret: TY_STRING });
  }
  if (
    prop === "startsWith" ||
    prop === "endsWith" ||
    prop === "includes"
  ) {
    return mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "search", type: TY_STRING, optional: false, rest: false },
        { name: "pos", type: TY_NUMBER, optional: true, rest: false },
      ],
      ret: TY_BOOLEAN,
    });
  }
  if (prop === "indexOf" || prop === "lastIndexOf" || prop === "charCodeAt") {
    return mkFunc(arena, { typeParams: [], params: [anyRest], ret: TY_NUMBER });
  }
  if (prop === "split") {
    const strArr = mkArray(arena, TY_STRING);
    return mkFunc(arena, {
      typeParams: [],
      params: [anyRest],
      ret: strArr,
    });
  }
  return undefined;
}

function builtinArrayMember(
  arena: Mut<TypeArena>,
  elem: Ty,
  readonly: boolean,
  prop: string,
): Ty | undefined {
  if (prop === "length") return TY_NUMBER;
  if (!readonly) {
    if (prop === "push" || prop === "unshift") {
      const elemArr = mkArray(arena, elem);
      return mkFunc(arena, {
        typeParams: [],
        params: [
          {
            name: "items",
            type: elemArr,
            optional: false,
            rest: true,
          },
        ],
        ret: TY_NUMBER,
      });
    }
    if (prop === "pop" || prop === "shift") {
      const retTy = makeUnion(arena, [elem, TY_UNDEFINED]);
      return mkFunc(arena, {
        typeParams: [],
        params: [],
        ret: retTy,
      });
    }
    if (prop === "splice" || prop === "sort" || prop === "reverse" || prop === "fill") {
      const anyArr = mkArray(arena, TY_ANY);
      const elemArr = mkArray(arena, elem);
      return mkFunc(arena, {
        typeParams: [],
        params: [
          {
            name: "args",
            type: anyArr,
            optional: false,
            rest: true,
          },
        ],
        ret: elemArr,
      });
    }
  }
  if (prop === "map") {
    const uTy = allocTy(arena, { kind: "typeParam", name: "U" });
    const cbTy = mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "value", type: elem, optional: false, rest: false },
        { name: "index", type: TY_NUMBER, optional: true, rest: false },
      ],
      ret: uTy,
    });
    const uArr = mkArray(arena, uTy);
    return mkFunc(arena, {
      typeParams: [{ name: "U" }],
      params: [{ name: "fn", type: cbTy, optional: false, rest: false }],
      ret: uArr,
    });
  }
  if (prop === "filter") {
    const cbTy = mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "value", type: elem, optional: false, rest: false },
        { name: "index", type: TY_NUMBER, optional: true, rest: false },
      ],
      ret: TY_ANY,
    });
    const elemArr = mkArray(arena, elem);
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "fn", type: cbTy, optional: false, rest: false }],
      ret: elemArr,
    });
  }
  if (prop === "forEach") {
    const cbTy = mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "value", type: elem, optional: false, rest: false },
        { name: "index", type: TY_NUMBER, optional: true, rest: false },
      ],
      ret: TY_VOID,
    });
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "fn", type: cbTy, optional: false, rest: false }],
      ret: TY_VOID,
    });
  }
  if (prop === "find") {
    const cbTy = mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "value", type: elem, optional: false, rest: false },
        { name: "index", type: TY_NUMBER, optional: true, rest: false },
      ],
      ret: TY_ANY,
    });
    const retTy = makeUnion(arena, [elem, TY_UNDEFINED]);
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "fn", type: cbTy, optional: false, rest: false }],
      ret: retTy,
    });
  }
  if (prop === "some" || prop === "every") {
    const cbTy = mkFunc(arena, {
      typeParams: [],
      params: [{ name: "value", type: elem, optional: false, rest: false }],
      ret: TY_ANY,
    });
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "fn", type: cbTy, optional: false, rest: false }],
      ret: TY_BOOLEAN,
    });
  }
  if (prop === "includes") {
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "search", type: elem, optional: false, rest: false }],
      ret: TY_BOOLEAN,
    });
  }
  if (prop === "indexOf" || prop === "lastIndexOf") {
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "search", type: elem, optional: false, rest: false }],
      ret: TY_NUMBER,
    });
  }
  if (prop === "join") {
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "sep", type: TY_STRING, optional: true, rest: false }],
      ret: TY_STRING,
    });
  }
  if (prop === "slice" || prop === "concat") {
    const anyArr = mkArray(arena, TY_ANY);
    const elemArr = mkArray(arena, elem);
    return mkFunc(arena, {
      typeParams: [],
      params: [
        {
          name: "args",
          type: anyArr,
          optional: false,
          rest: true,
        },
      ],
      ret: elemArr,
    });
  }
  if (prop === "reduce") {
    const anyArr = mkArray(arena, TY_ANY);
    return mkFunc(arena, {
      typeParams: [],
      params: [
        {
          name: "args",
          type: anyArr,
          optional: false,
          rest: true,
        },
      ],
      ret: TY_ANY,
    });
  }
  return undefined;
}

function builtinMapMember(
  arena: Mut<TypeArena>,
  key: Ty,
  val: Ty,
  prop: string,
): Ty | undefined {
  if (prop === "size") return TY_NUMBER;
  if (prop === "get") {
    const retTy = makeUnion(arena, [val, TY_UNDEFINED]);
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "key", type: key, optional: false, rest: false }],
      ret: retTy,
    });
  }
  if (prop === "set") {
    const mapTy = allocTy(arena, { kind: "map", key, val });
    return mkFunc(arena, {
      typeParams: [],
      params: [
        { name: "key", type: key, optional: false, rest: false },
        { name: "value", type: val, optional: false, rest: false },
      ],
      ret: mapTy,
    });
  }
  if (prop === "has" || prop === "delete") {
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "key", type: key, optional: false, rest: false }],
      ret: TY_BOOLEAN,
    });
  }
  if (prop === "clear") {
    return mkFunc(arena, { typeParams: [], params: [], ret: TY_VOID });
  }
  return undefined;
}

function builtinSetMember(
  arena: Mut<TypeArena>,
  elem: Ty,
  prop: string,
): Ty | undefined {
  if (prop === "size") return TY_NUMBER;
  if (prop === "add") {
    const setTy = allocTy(arena, { kind: "set", elem });
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "value", type: elem, optional: false, rest: false }],
      ret: setTy,
    });
  }
  if (prop === "has" || prop === "delete") {
    return mkFunc(arena, {
      typeParams: [],
      params: [{ name: "value", type: elem, optional: false, rest: false }],
      ret: TY_BOOLEAN,
    });
  }
  if (prop === "clear") {
    return mkFunc(arena, { typeParams: [], params: [], ret: TY_VOID });
  }
  return undefined;
}

function checkCallExpr(
  c: Mut<TsChecker>,
  calleeTy: Ty,
  typeArgs: Ref<TypeNode[]>,
  args: Ref<Expr[]>,
  optional: boolean,
  start: usize,
  end: usize,
): Ty {
  if (calleeTy === TY_ANY) {
    for (const a of args) checkExpr(c, a, undefined);
    return TY_ANY;
  }
  const nullish = containsNullish(c.arena, calleeTy);
  if (
    c.options.strictNullChecks &&
    !optional &&
    (nullish.hasNull || nullish.hasUndefined)
  ) {
    emitNullishDiag(c, nullish.hasNull, nullish.hasUndefined, start, end);
  }
  const base = stripNullish(c.arena, calleeTy, true, true);
  const bn: Ref<TsTypeDesc> = c.arena.nodes[base];
  let sig: TsSig | undefined = undefined;
  if (bn.kind === "func") {
    sig = cloneSig(bn.sig);
  } else if (bn.kind === "object" && bn.callSigs.length > 0) {
    sig = cloneSig(bn.callSigs[0]);
  }
  if (sig === undefined) {
    for (const a of args) checkExpr(c, a, undefined);
    const msg = `This expression is not callable. Type '${typeToString(c.arena, calleeTy)}' has no call signatures.`;
    addDiag(c, "TS2349", msg, start, end);
    return TY_ANY;
  }
  const ret = checkCallWithSig(c, sig!, typeArgs, args, start, end);
  return optional && (nullish.hasNull || nullish.hasUndefined)
    ? makeUnion(c.arena, [ret, TY_UNDEFINED])
    : ret;
}

function checkCallWithSig(
  c: Mut<TsChecker>,
  rawSig: Ref<TsSig>,
  typeArgs: Ref<TypeNode[]>,
  args: Ref<Expr[]>,
  start: usize,
  end: usize,
): Ty {
  // Check argument count
  let hasSpread = false;
  for (const a of args) {
    if (a.kind === "spread") hasSpread = true;
  }
  let minArgs: usize = 0;
  for (const p of rawSig.params) {
    if (!p.optional && !p.rest) minArgs++;
  }
  const hasRest =
    rawSig.params.length > 0 && rawSig.params[rawSig.params.length - 1].rest;
  const maxArgs = rawSig.params.length;
  if (!hasSpread) {
    if (args.length < minArgs || (!hasRest && args.length > maxArgs)) {
      if (minArgs === maxArgs && !hasRest) {
        addDiag(
          c,
          "TS2554",
          `Expected ${minArgs} arguments, but got ${args.length}.`,
          start,
          end,
        );
      } else if (hasRest) {
        addDiag(
          c,
          "TS2554",
          `Expected at least ${minArgs} arguments, but got ${args.length}.`,
          start,
          end,
        );
      } else {
        addDiag(
          c,
          "TS2554",
          `Expected ${minArgs}-${maxArgs} arguments, but got ${args.length}.`,
          start,
          end,
        );
      }
    }
  }

  // Resolve explicit type arguments or infer them from arguments
  let subst = new Map<string, Ty>();
  if (rawSig.typeParams.length > 0) {
    if (typeArgs.length > 0) {
      for (let i: usize = 0; i < rawSig.typeParams.length; i++) {
        const tp: Ref<TsTypeParamDef> = rawSig.typeParams[i];
        const ta =
          i < typeArgs.length
            ? resolveTypeNode(c, typeArgs[i])
            : tp.defaultTy ?? TY_ANY;
        subst.set(tp.name, ta);
      }
    }
  }

  // Evaluate arguments with contextual parameter types (and infer generic type params)
  let argTys: Ty[] = [];
  for (let i: usize = 0; i < args.length; i++) {
    const a: Ref<Expr> = args[i];
    let pDef: TsParamDef | undefined = undefined;
    if (i < rawSig.params.length) {
      pDef = cloneParamDef(rawSig.params[i]);
    } else if (hasRest) {
      pDef = cloneParamDef(rawSig.params[rawSig.params.length - 1]);
    }
    let expectedTy: Ty | undefined = undefined;
    if (pDef !== undefined) {
      const rawP = pDef!.rest
        ? arrayElemOf(c.arena, pDef!.type)
        : pDef!.type;
      expectedTy =
        subst.size > 0 ? substituteTy(c.arena, rawP, subst) : rawP;
    }
    const aty = checkExpr(c, a, expectedTy);
    argTys.push(aty);
    if (rawSig.typeParams.length > 0 && typeArgs.length === 0 && pDef !== undefined) {
      const rawP = pDef!.rest
        ? arrayElemOf(c.arena, pDef!.type)
        : pDef!.type;
      inferTypeArgsFromPair(c.arena, rawP, aty, subst);
    }
  }

  // Fill any un-inferred type params with defaults or unknown
  for (const tp of rawSig.typeParams) {
    if (!subst.has(tp.name)) {
      subst.set(tp.name, tp.defaultTy ?? TY_UNKNOWN);
    } else if (tp.constraint !== undefined) {
      const chosen = subst.get(tp.name)!;
      let seen = new Set<string>();
      if (
        !isAssignable(
          c.arena,
          chosen,
          tp.constraint!,
          c.options.strictNullChecks,
          seen,
        )
      ) {
        const msg = `Argument of type '${typeToString(c.arena, chosen)}' does not satisfy constraint '${typeToString(c.arena, tp.constraint!)}'.`;
        addDiag(c, "TS2345", msg, start, end);
      }
    }
  }

  const instSig =
    subst.size > 0 ? substituteSig(c.arena, rawSig, subst) : cloneSig(rawSig);

  // Check each argument against its instantiated parameter type
  for (let i: usize = 0; i < args.length; i++) {
    if (args[i].kind === "spread") continue;
    let pDef: TsParamDef | undefined = undefined;
    if (i < instSig.params.length) {
      pDef = cloneParamDef(instSig.params[i]);
    } else if (hasRest) {
      pDef = cloneParamDef(instSig.params[instSig.params.length - 1]);
    }
    if (pDef === undefined) continue;
    const expected = pDef!.rest
      ? arrayElemOf(c.arena, pDef!.type)
      : pDef!.optional && c.options.strictNullChecks
        ? makeUnion(c.arena, [pDef!.type, TY_UNDEFINED])
        : pDef!.type;
    let seen = new Set<string>();
    if (
      !isAssignable(
        c.arena,
        argTys[i],
        expected,
        c.options.strictNullChecks,
        seen,
      )
    ) {
      const msg = `Argument of type '${typeToString(c.arena, argTys[i])}' is not assignable to parameter of type '${typeToString(c.arena, expected)}'.`;
      addDiag(c, "TS2345", msg, args[i].start, args[i].end);
    }
  }

  return instSig.ret;
}

// ============================================================================
// Single-File & Multi-File Project Checking
// ============================================================================

function checkSingleFileIntoChecker(
  c: Mut<TsChecker>,
  filePath: string,
): ModuleExports {
  c.checkingModules.add(filePath);
  let src: string;
  try {
    src = readFileSync(filePath, "utf8");
  } catch (_e) {
    c.checkingModules.delete(filePath);
    return {
      values: new Map<string, Ty>(),
      types: new Map<string, GenericTypeDecl>(),
    };
  }
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    const parsed = parseRecovering(src, ids);
    for (const err of parsed.errors) {
      addDiag(c, "TS1005", err.message, err.start, err.end);
    }
    program = parsed.program;
  } catch (e) {
    addDiag(c, "TS1005", (e as { message: string }).message, 0, 0);
  }
  let exports = newModuleExports();
  hoistDeclarations(c, program, exports, true);
  checkStmts(c, program, exports, true);

  let diagsCopy: TsCheckDiagnostic[] = [];
  for (const d of c.diagnostics) {
    diagsCopy.push({
      code: d.code,
      file: d.file,
      message: d.message,
      start: d.start,
      end: d.end,
    });
    c.allDiagnostics.push({
      code: d.code,
      file: d.file,
      message: d.message,
      start: d.start,
      end: d.end,
    });
  }
  c.fileReports.set(filePath, {
    file: filePath,
    src,
    diagnostics: diagsCopy,
  });
  c.moduleCache.set(filePath, cloneModuleExports(exports));
  c.checkingModules.delete(filePath);
  return exports;
}

export function checkTsSource(
  src: string,
  file: string = "input.ts",
  options?: TsCheckOptions,
): TsCheckDiagnostic[] {
  const opts: TsCheckOptions =
    options !== undefined ? options! : defaultTsCheckOptions();
  let c = newChecker(file, opts);
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    const parsed = parseRecovering(src, ids);
    for (const err of parsed.errors) {
      addDiag(c, "TS1005", err.message, err.start, err.end);
    }
    program = parsed.program;
  } catch (e) {
    addDiag(c, "TS1005", (e as { message: string }).message, 0, 0);
  }
  let ignored = newModuleExports();
  hoistDeclarations(c, program, ignored, false);
  checkStmts(c, program, ignored, false);
  return c.diagnostics;
}

// ============================================================================
// tsconfig.json Include / Exclude Matching & Project Entry
// ============================================================================

function globMatchAt(
  pat: string,
  pi: usize,
  str: string,
  si: usize,
  failed: Mut<Set<usize>>,
): boolean {
  const pn = pat.length;
  const sn = str.length;
  const state = pi * (sn + 1) + si;
  if (failed.has(state)) return false;

  let curPi = pi;
  let curSi = si;
  while (curPi < pn) {
    if (pat[curPi] === "*" && curPi + 1 < pn && pat[curPi + 1] === "*") {
      if (curPi + 2 < pn && pat[curPi + 2] === "/") {
        const nextPi = curPi + 3;
        if (globMatchAt(pat, nextPi, str, curSi, failed)) return true;
        for (let k = curSi; k < sn; k++) {
          if (str[k] === "/") {
            if (globMatchAt(pat, nextPi, str, k + 1, failed)) return true;
          }
        }
        failed.add(state);
        return false;
      }
      const nextPi = curPi + 2;
      if (nextPi >= pn) return true;
      for (let k = curSi; k <= sn; k++) {
        if (globMatchAt(pat, nextPi, str, k, failed)) return true;
      }
      failed.add(state);
      return false;
    }
    if (pat[curPi] === "*") {
      const nextPi = curPi + 1;
      for (let k = curSi; k <= sn; k++) {
        if (globMatchAt(pat, nextPi, str, k, failed)) return true;
        if (k < sn && str[k] === "/") break;
      }
      failed.add(state);
      return false;
    }
    if (curSi >= sn) {
      failed.add(state);
      return false;
    }
    if (pat[curPi] === "?") {
      if (str[curSi] === "/") {
        failed.add(state);
        return false;
      }
      curPi++;
      curSi++;
      continue;
    }
    if (pat[curPi] !== str[curSi]) {
      failed.add(state);
      return false;
    }
    curPi++;
    curSi++;
  }
  if (curSi === sn) return true;
  failed.add(state);
  return false;
}

function globMatches(pattern: string, relPath: string): boolean {
  let pat = pattern.replace(/^\.\//, "");
  // In tsconfig, a bare directory like "src" means "src/**/*"
  if (!pat.includes("*") && !pat.includes("?") && !/\.[a-zA-Z0-9]+$/.test(pat)) {
    const prefix = pat.endsWith("/") ? pat : `${pat}/`;
    if (relPath === pat || relPath.startsWith(prefix)) return true;
  }
  let failed = new Set<usize>();
  return globMatchAt(pat, 0, relPath, 0, failed);
}

function matchesAnyGlob(patterns: Ref<string[]>, relPath: string): boolean {
  for (const p of patterns) {
    if (globMatches(p, relPath)) return true;
  }
  return false;
}

function optionsFromConfig(config: Ref<TsConfig>): TsCheckOptions {
  const strict = config.strict === true;
  let pathsCopy: { [pattern: string]: string[] } | undefined = undefined;
  if (config.paths !== undefined) {
    pathsCopy = config.paths!.clone();
  }
  return {
    strict,
    noImplicitAny: config.noImplicitAny ?? strict,
    strictNullChecks: config.strictNullChecks ?? strict,
    baseUrl: config.baseUrl,
    paths: pathsCopy,
    pathsBase: config.pathsBase,
    configPath: config.path,
  };
}

function collectProjectFiles(
  target: string,
  config: Ref<TsConfig | undefined>,
): { files: string[]; problems: string[] } {
  let files: string[] = [];
  let problems: string[] = [];
  const abs = resolve(target);
  if (!existsSync(abs)) {
    problems.push(`fishc check --ts: can't find '${target}'`);
    return { files, problems };
  }
  let isDir: boolean;
  try {
    isDir = statSync(abs).isDirectory();
  } catch (e) {
    problems.push(
      `fishc check --ts: can't read '${target}': ${(e as { message: string }).message}`,
    );
    return { files, problems };
  }

  if (!isDir && basename(abs) !== "tsconfig.json") {
    files.push(abs);
    return { files, problems };
  }

  const rootDir = isDir ? abs : dirname(abs);
  if (config !== undefined && config!.files !== undefined && config!.files!.length > 0) {
    for (const f of config!.files!) {
      const full = resolve(dirname(config!.path), f);
      if (existsSync(full)) files.push(full);
      else problems.push(`fishc check --ts: file '${f}' listed in tsconfig.json not found`);
    }
  }

  const hasExplicitFiles =
    config !== undefined && config!.files !== undefined && config!.files!.length > 0;
  const hasInclude =
    config !== undefined && config!.include !== undefined && config!.include!.length > 0;

  if (!hasExplicitFiles || hasInclude) {
    let all = sources(rootDir);
    all.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    const excl: string[] =
      config !== undefined && config!.exclude !== undefined
        ? [...config!.exclude!]
        : ["node_modules", "dist", "build"];
    const baseDir = config !== undefined ? dirname(config!.path) : rootDir;
    for (const f of all) {
      const rel = relative(baseDir, f).split(sep).join("/");
      if (matchesAnyGlob(excl, rel)) continue;
      if (hasInclude && !matchesAnyGlob(config!.include!, rel)) continue;
      if (!files.includes(f)) files.push(f);
    }
  }

  return { files, problems };
}

export function checkTsProject(target: string): TsCheckResult {
  const abs = resolve(target);
  let problems: string[] = [];
  if (!existsSync(abs)) {
    return {
      files: [],
      diagnostics: [],
      problems: [`fishc check --ts: can't find '${target}'`],
    };
  }
  let isDir: boolean;
  try {
    isDir = statSync(abs).isDirectory();
  } catch (e) {
    return {
      files: [],
      diagnostics: [],
      problems: [
        `fishc check --ts: can't read '${target}': ${(e as { message: string }).message}`,
      ],
    };
  }

  const configPath: string | undefined =
    !isDir && basename(abs) === "tsconfig.json"
      ? abs
      : findTsConfig(isDir ? abs : dirname(abs));

  let config: TsConfig | undefined = undefined;
  let opts = defaultTsCheckOptions();
  if (configPath !== undefined) {
    try {
      const cfg = readTsConfig(configPath!);
      opts = optionsFromConfig(cfg);
      config = cfg;
    } catch (e) {
      problems.push((e as { message: string }).message);
      return { configPath, files: [], diagnostics: [], problems };
    }
  }

  const collected = collectProjectFiles(target, config);
  for (const p of collected.problems) problems.push(p);

  let checker = newChecker(abs, opts, config);
  for (const f of collected.files) {
    if (!checker.moduleCache.has(f)) {
      loadModuleExports(checker, f);
    }
  }

  let reports: TsCheckFileReport[] = [];
  for (const [, rep] of checker.fileReports) {
    reports.push(rep.clone());
  }
  reports.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));

  return {
    configPath,
    files: reports,
    diagnostics: checker.allDiagnostics,
    problems,
  };
}

// Detects whether `fishc check <target>` should automatically run in TypeScript mode:
// a `.ts`/`.tsx`/`.mts` file, a `tsconfig.json`, or a directory containing `tsconfig.json`
// and no `fish.toml`.
export function isAutoTsCheckTarget(
  target: string | undefined,
  cwd: string,
): boolean {
  if (target !== undefined) {
    if (/\.(ts|tsx|mts|cts)$/.test(target!)) return true;
    if (basename(target!) === "tsconfig.json") return true;
    const abs = resolve(cwd, target!);
    if (existsSync(abs)) {
      try {
        if (statSync(abs).isDirectory()) {
          return (
            existsSync(join(abs, "tsconfig.json")) &&
            !existsSync(join(abs, "fish.toml"))
          );
        }
      } catch (_e) {}
    }
    return false;
  }
  return (
    existsSync(join(cwd, "tsconfig.json")) &&
    !existsSync(join(cwd, "fish.toml"))
  );
}

// ============================================================================
// Diagnostic Formatting (Human and --json)
// ============================================================================

export function formatTsCheckHuman(
  result: Ref<TsCheckResult>,
  showPath: (p: string) => string,
): string {
  let srcByFile = new Map<string, string>();
  for (const f of result.files) srcByFile.set(f.file, f.src);
  let blocks: string[] = [];
  for (const d of result.diagnostics) {
    const src = srcByFile.get(d.file) ?? "";
    const err = new CompileError(d.code, d.message, d.start, d.end);
    blocks.push(formatError(err, showPath(d.file), src, "error"));
  }
  return blocks.join("\n");
}

export function formatTsCheckJson(
  result: Ref<TsCheckResult>,
  showPath: (p: string) => string,
): string {
  let srcByFile = new Map<string, string>();
  for (const f of result.files) srcByFile.set(f.file, f.src);
  let reported: {
    file: string;
    code: string;
    level: string;
    message: string;
    start: usize;
    end: usize;
    line: usize;
    column: usize;
    endLine: usize;
    endColumn: usize;
  }[] = [];
  for (const d of result.diagnostics) {
    const src = srcByFile.get(d.file) ?? "";
    const from = locate(src, d.start);
    const until = locate(src, d.end);
    reported.push({
      file: showPath(d.file),
      code: d.code,
      level: "error",
      message: d.message,
      start: d.start,
      end: d.end,
      line: from.line,
      column: from.col,
      endLine: until.line,
      endColumn: until.col,
    });
  }
  return JSON.stringify(
    {
      mode: "typescript",
      config:
        result.configPath !== undefined
          ? showPath(result.configPath!)
          : undefined,
      files: result.files.length,
      errors: reported.length,
      diagnostics: reported,
    },
    null,
    2,
  );
}
