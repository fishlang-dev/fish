// `fishc port --equiv`: opt-in equivalence tests between each ported Fish function and its
// TypeScript original under Bun, using deterministic generated inputs, reporting the first
// disagreeing input per function, and passing over functions with I/O, side effects, or
// unsupported types.
import { spawnSync, which } from "std:child_process";
import {
  existsSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join, relative, resolve } from "std:path";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import { scratchDir } from "./objectcache.fsh";
import {
  parse,
  type Expr,
  type Param,
  type Pattern,
  type Stmt,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { isTestFile } from "./suites.fsh";
import { sources } from "./survey.fsh";

export const DEFAULT_EQUIV_SAMPLES: usize = 24;
export const DEFAULT_EQUIV_SEED: u64 = 1;

export type EquivOptions = {
  samples: usize;
  seed: u64;
};

export type FuncEquivStatus = "pass" | "fail" | "skip" | "error";

export type FuncEquiv = {
  name: string;
  status: FuncEquivStatus;
  tested: usize;
  reason?: string;
  failingInput?: string;
  tsOutput?: string;
  fishOutput?: string;
};

export type FileEquiv = {
  file: string;
  portFile: string;
  functions: FuncEquiv[];
  error?: string;
};

export type EquivReport = {
  files: usize;
  samples: usize;
  seed: u64;
  missingPort: string[];
  results: FileEquiv[];
};

type EquivField = {
  name: string;
  type: EquivType;
  optional: boolean;
};

type EquivType =
  | { kind: "int"; signed: boolean; bits: usize; fishType: string }
  | { kind: "float"; fishType: string }
  | { kind: "string" }
  | { kind: "boolean" }
  | { kind: "null" }
  | { kind: "array"; element: EquivType }
  | { kind: "object"; fields: EquivField[] }
  | { kind: "nullable"; inner: EquivType };

type JsonEntry = { key: string; value: JsonVal };

type JsonVal =
  | { kind: "null" }
  | { kind: "bool"; value: boolean }
  | { kind: "int"; value: i64 }
  | { kind: "float"; value: f64 }
  | { kind: "string"; value: string }
  | { kind: "array"; items: JsonVal[] }
  | { kind: "object"; entries: JsonEntry[] };

type FuncInfo = {
  name: string;
  exported: boolean;
  isAsync: boolean;
  isGenerator: boolean;
  hasTypeParams: boolean;
  params: Param[];
  returnType: TypeNode | undefined;
  throws: boolean;
  bodyText: string;
  stmtIndex: usize;
  isArrowOrExpr: boolean;
};

type TypeDecl =
  | { kind: "alias"; type: TypeNode }
  | { kind: "interface"; members: TypeMember[] };

type ModuleSummary = {
  funcs: Map<string, FuncInfo>;
  funcOrder: string[];
  types: Map<string, TypeDecl>;
  mutableGlobals: Set<string>;
  constGlobals: Set<string>;
  ioImports: Set<string>;
};

type TestableFunc = {
  name: string;
  params: EquivType[];
  throws: boolean;
  cases: JsonVal[][];
};

const IO_GLOBALS = new Set<string>([
  "console",
  "process",
  "Bun",
  "Deno",
  "fs",
  "fsPromises",
  "child_process",
  "http",
  "https",
  "http2",
  "net",
  "dgram",
  "tls",
  "fetch",
  "alert",
  "prompt",
  "confirm",
  "setTimeout",
  "setInterval",
  "setImmediate",
  "clearTimeout",
  "clearInterval",
  "queueMicrotask",
  "Date",
  "performance",
  "localStorage",
  "sessionStorage",
  "document",
  "window",
  "XMLHttpRequest",
  "WebSocket",
]);

const IO_MODULES = new Set<string>([
  "fs",
  "fs/promises",
  "child_process",
  "pty",
  "http",
  "https",
  "http2",
  "net",
  "dgram",
  "tls",
  "dns",
  "dns/promises",
  "sqlite",
  "bun:sqlite",
  "process",
  "tty",
  "env",
  "durable",
  "trace",
  "webhook",
  "updater",
  "site",
  "services",
  "git",
  "worker",
  "s3",
  "postgres",
  "redis",
  "grpc",
  "kafka",
  "nats",
  "mqtt",
  "mongodb",
  "amqp",
  "mysql",
  "smtp",
  "sentry",
  "proxy",
  "systemd",
  "kv",
  "mmap",
  "migrations",
  "express",
  "mcp",
  "oauth",
  "github",
  "jsonrpc",
  "cli",
  "stdin",
  "readline",
]);

const MUTATING_METHODS = new Set<string>([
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
  "delete",
  "clear",
  "add",
]);

function normalizeModuleName(spec: string): string {
  if (spec.startsWith("std:")) return spec.slice(4);
  if (spec.startsWith("node:")) return spec.slice(5);
  return spec;
}

function collectPatternNames(p: Ref<Pattern>, out: Mut<Set<string>>): void {
  switch (p.kind) {
    case "ident":
      out.add(p.name);
      return;
    case "array":
      for (const el of p.elements)
        if (el !== undefined) collectPatternNames(el!, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "object":
      for (const prop of p.props) collectPatternNames(prop.value, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "default":
      collectPatternNames(p.target, out);
      return;
    default:
      return;
  }
}

function summarizeModule(src: string, program: Ref<Stmt[]>): ModuleSummary {
  let funcs = new Map<string, FuncInfo>();
  let funcOrder: string[] = [];
  let types = new Map<string, TypeDecl>();
  let mutableGlobals = new Set<string>();
  let constGlobals = new Set<string>();
  let ioImports = new Set<string>();

  for (let i: usize = 0; i < program.length; i++) {
    const st: Ref<Stmt> = program[i]!;
    if (st.kind === "import") {
      const mod = normalizeModuleName(st.module);
      if (IO_MODULES.has(mod)) {
        if (st.default !== undefined) ioImports.add(st.default!);
        if (st.namespace !== undefined) ioImports.add(st.namespace!);
        if (st.named !== undefined)
          for (const spec of st.named!) ioImports.add(spec.alias ?? spec.name);
      }
      continue;
    }

    const exported = st.kind === "export";
    const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;

    if (inner.kind === "typeAlias" && inner.typeParams.length === 0) {
      types.set(inner.name, { kind: "alias", type: inner.type.clone() });
      continue;
    }
    if (
      inner.kind === "interface" &&
      inner.typeParams.length === 0 &&
      inner.extends.length === 0
    ) {
      types.set(inner.name, {
        kind: "interface",
        members: inner.members.clone(),
      });
      continue;
    }
    if (
      inner.kind === "function" &&
      inner.name !== "" &&
      inner.body !== undefined
    ) {
      const bodyText = src.slice(inner.start as i64, inner.end as i64);
      funcs.set(inner.name, {
        name: inner.name,
        exported,
        isAsync: inner.async,
        isGenerator: inner.generator,
        hasTypeParams: inner.typeParams.length > 0,
        params: inner.params.clone(),
        returnType:
          inner.returnType !== undefined
            ? inner.returnType!.clone()
            : undefined,
        throws: inner.throws !== undefined,
        bodyText,
        stmtIndex: i,
        isArrowOrExpr: false,
      });
      funcOrder.push(inner.name);
      continue;
    }
    if (inner.kind === "let") {
      for (const d of inner.declarations) {
        const maybeInit: Ref<Expr | undefined> = d.init;
        if (
          d.target.kind === "ident" &&
          maybeInit !== undefined &&
          (maybeInit!.kind === "arrow" || maybeInit!.kind === "function")
        ) {
          const init: Ref<Expr> = maybeInit!;
          const bodyText = src.slice(init.start as i64, init.end as i64);
          if (init.kind === "arrow") {
            funcs.set(d.target.name, {
              name: d.target.name,
              exported,
              isAsync: init.async,
              isGenerator: false,
              hasTypeParams: init.typeParams.length > 0,
              params: init.params.clone(),
              returnType:
                init.returnType !== undefined
                  ? init.returnType!.clone()
                  : undefined,
              throws: init.throws !== undefined,
              bodyText,
              stmtIndex: i,
              isArrowOrExpr: true,
            });
            funcOrder.push(d.target.name);
          } else if (init.kind === "function") {
            funcs.set(d.target.name, {
              name: d.target.name,
              exported,
              isAsync: init.async,
              isGenerator: init.generator,
              hasTypeParams: init.typeParams.length > 0,
              params: init.params.clone(),
              returnType:
                init.returnType !== undefined
                  ? init.returnType!.clone()
                  : undefined,
              throws: false,
              bodyText,
              stmtIndex: i,
              isArrowOrExpr: true,
            });
            funcOrder.push(d.target.name);
          }
          if (inner.keyword === "let" || inner.keyword === "var")
            mutableGlobals.add(d.target.name);
          continue;
        }
        let names = new Set<string>();
        collectPatternNames(d.target, names);
        for (const n of names) {
          if (inner.keyword === "let" || inner.keyword === "var")
            mutableGlobals.add(n);
          else constGlobals.add(n);
        }
      }
    }
  }

  return {
    funcs,
    funcOrder,
    types,
    mutableGlobals,
    constGlobals,
    ioImports,
  };
}

function rootIdentName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member") return rootIdentName(e.object);
  if (e.kind === "index") return rootIdentName(e.object);
  if (e.kind === "nonNull") return rootIdentName(e.expr);
  return undefined;
}

function collectLocalsInBody(n: AnyNode, out: Mut<Set<string>>): void {
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    if (s.kind === "let") {
      for (const d of s.declarations) collectPatternNames(d.target, out);
    } else if (s.kind === "function" && s.name !== "") {
      out.add(s.name);
    } else if (s.kind === "forIn" || s.kind === "forOf") {
      if (s.left.kind === "let") {
        for (const d of s.left.declarations) collectPatternNames(d.target, out);
      } else if (s.left.kind === "ident") {
        out.add(s.left.name);
      } else if (s.left.kind === "array") {
        for (const el of s.left.elements)
          if (el !== undefined) collectPatternNames(el!, out);
        if (s.left.rest !== undefined) collectPatternNames(s.left.rest!, out);
      } else if (s.left.kind === "object") {
        for (const prop of s.left.props) collectPatternNames(prop.value, out);
        if (s.left.rest !== undefined) collectPatternNames(s.left.rest!, out);
      } else if (s.left.kind === "default") {
        collectPatternNames(s.left.target, out);
      }
    } else if (s.kind === "try" && s.param !== undefined) {
      collectPatternNames(s.param!, out);
    }
  }
  forEachChild(n, (c) => collectLocalsInBody(c, out));
}

function analyzeFuncBody(
  program: Ref<Stmt[]>,
  info: Ref<FuncInfo>,
  summary: Ref<ModuleSummary>,
  locals: Mut<Set<string>>,
  scan: Mut<EffectScan>,
): void {
  const top: Ref<Stmt> = program[info.stmtIndex]!;
  const inner: Ref<Stmt> = top.kind === "export" ? top.body : top;
  if (
    !info.isArrowOrExpr &&
    inner.kind === "function" &&
    inner.body !== undefined
  ) {
    for (const s of inner.body!)
      collectLocalsInBody({ of: "stmt", node: s }, locals);
    for (const s of inner.body!)
      scanNodeEffects({ of: "stmt", node: s }, locals, summary, scan);
    return;
  }
  if (inner.kind === "let") {
    for (const d of inner.declarations) {
      if (d.target.kind === "ident" && d.target.name === info.name) {
        const maybeInit: Ref<Expr | undefined> = d.init;
        if (maybeInit === undefined) continue;
        const init: Ref<Expr> = maybeInit!;
        if (init.kind === "arrow") {
          if (Array.isArray(init.body)) {
            for (const s of init.body)
              collectLocalsInBody({ of: "stmt", node: s }, locals);
            for (const s of init.body)
              scanNodeEffects({ of: "stmt", node: s }, locals, summary, scan);
          } else {
            collectLocalsInBody({ of: "expr", node: init.body }, locals);
            scanNodeEffects(
              { of: "expr", node: init.body },
              locals,
              summary,
              scan,
            );
          }
        } else if (init.kind === "function") {
          for (const s of init.body)
            collectLocalsInBody({ of: "stmt", node: s }, locals);
          for (const s of init.body)
            scanNodeEffects({ of: "stmt", node: s }, locals, summary, scan);
        }
      }
    }
  }
}

type EffectScan = {
  reason: string | undefined;
  callees: Set<string>;
};

function scanNodeEffects(
  n: AnyNode,
  locals: Ref<Set<string>>,
  summary: Ref<ModuleSummary>,
  out: Mut<EffectScan>,
): void {
  if (out.reason !== undefined) return;
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "unsafe") {
      out.reason = "unsafe block";
      return;
    }
    if (e.kind === "unary" && e.op === "await") {
      out.reason = "await expression";
      return;
    }
    if (e.kind === "ident") {
      if (!locals.has(e.name)) {
        if (IO_GLOBALS.has(e.name)) {
          out.reason = e.name;
          return;
        }
        if (summary.ioImports.has(e.name)) {
          out.reason = `imported I/O '${e.name}'`;
          return;
        }
        if (summary.mutableGlobals.has(e.name)) {
          out.reason = `mutable module state '${e.name}'`;
          return;
        }
      }
    } else if (e.kind === "member") {
      if (
        e.object.kind === "ident" &&
        !locals.has(e.object.name) &&
        ((e.object.name === "Math" && e.name === "random") ||
          (e.object.name === "crypto" &&
            (e.name === "randomUUID" || e.name === "getRandomValues")))
      ) {
        out.reason = `${e.object.name}.${e.name}`;
        return;
      }
    } else if (e.kind === "assign") {
      const root = rootIdentName(e.target);
      if (
        root !== undefined &&
        !locals.has(root!) &&
        (summary.mutableGlobals.has(root!) || summary.constGlobals.has(root!))
      ) {
        out.reason = `mutates module state '${root!}'`;
        return;
      }
    } else if (e.kind === "update") {
      const root = rootIdentName(e.operand);
      if (
        root !== undefined &&
        !locals.has(root!) &&
        (summary.mutableGlobals.has(root!) || summary.constGlobals.has(root!))
      ) {
        out.reason = `mutates module state '${root!}'`;
        return;
      }
    } else if (e.kind === "call") {
      if (e.callee.kind === "ident") {
        if (e.callee.name === "todo") {
          out.reason = "body is todo()";
          return;
        }
        if (!locals.has(e.callee.name) && summary.funcs.has(e.callee.name))
          out.callees.add(e.callee.name);
      } else if (
        e.callee.kind === "member" &&
        MUTATING_METHODS.has(e.callee.name)
      ) {
        const root = rootIdentName(e.callee.object);
        if (
          root !== undefined &&
          !locals.has(root!) &&
          (summary.mutableGlobals.has(root!) || summary.constGlobals.has(root!))
        ) {
          out.reason = `mutates module state '${root!}'`;
          return;
        }
      }
    }
  }
  forEachChild(n, (c) => scanNodeEffects(c, locals, summary, out));
}

// Computes direct and transitive side-effect reasons for every top-level function in `program`.
function moduleEffects(
  program: Ref<Stmt[]>,
  summary: Ref<ModuleSummary>,
): Map<string, string> {
  let reasons = new Map<string, string>();
  let callGraph = new Map<string, Set<string>>();

  for (const name of summary.funcOrder) {
    const info = summary.funcs.get(name)!;
    if (info.isAsync) {
      reasons.set(name, "async function");
      continue;
    }
    let locals = new Set<string>();
    for (const p of info.params) collectPatternNames(p.pattern, locals);
    let scan: EffectScan = { reason: undefined, callees: new Set<string>() };
    analyzeFuncBody(program, info, summary, locals, scan);
    if (scan.reason !== undefined) {
      reasons.set(name, scan.reason!);
    } else {
      callGraph.set(name, scan.callees);
    }
  }

  let changed = true;
  while (changed) {
    changed = false;
    for (const [fn, callees] of callGraph) {
      if (reasons.has(fn)) continue;
      for (const callee of callees) {
        const why = reasons.get(callee);
        if (why !== undefined) {
          reasons.set(fn, `calls '${callee}' (${why!})`);
          changed = true;
          break;
        }
      }
    }
  }
  return reasons;
}

function isMutParamType(t: Ref<TypeNode>): boolean {
  return t.kind === "ref" && t.name === "Mut";
}

function resolveEquivType(
  t: Ref<TypeNode>,
  fshTypes: Ref<Map<string, TypeDecl>>,
  tsTypes: Ref<Map<string, TypeDecl>>,
  allowRef: boolean,
  visiting: Mut<Set<string>>,
): EquivType | undefined {
  if (t.kind === "ref") {
    if (t.name === "Ref" && t.args.length === 1) {
      if (!allowRef) return undefined;
      return resolveEquivType(t.args[0]!, fshTypes, tsTypes, false, visiting);
    }
    if (t.name === "Mut") return undefined;
    if (t.name === "number" || t.name === "f64")
      return { kind: "float", fishType: "number" };
    if (t.name === "f32") return { kind: "float", fishType: "f32" };
    if (t.name === "i64")
      return { kind: "int", signed: true, bits: 64, fishType: "i64" };
    if (t.name === "i32")
      return { kind: "int", signed: true, bits: 32, fishType: "i32" };
    if (t.name === "i16")
      return { kind: "int", signed: true, bits: 16, fishType: "i16" };
    if (t.name === "i8")
      return { kind: "int", signed: true, bits: 8, fishType: "i8" };
    if (t.name === "isize")
      return { kind: "int", signed: true, bits: 64, fishType: "isize" };
    if (t.name === "u64")
      return { kind: "int", signed: false, bits: 64, fishType: "u64" };
    if (t.name === "u32")
      return { kind: "int", signed: false, bits: 32, fishType: "u32" };
    if (t.name === "u16")
      return { kind: "int", signed: false, bits: 16, fishType: "u16" };
    if (t.name === "u8")
      return { kind: "int", signed: false, bits: 8, fishType: "u8" };
    if (t.name === "usize")
      return { kind: "int", signed: false, bits: 64, fishType: "usize" };
    if (t.name === "string") return { kind: "string" };
    if (t.name === "boolean") return { kind: "boolean" };
    if (t.name === "null") return { kind: "null" };
    if (
      (t.name === "Array" || t.name === "ReadonlyArray") &&
      t.args.length === 1
    ) {
      const el = resolveEquivType(
        t.args[0]!,
        fshTypes,
        tsTypes,
        false,
        visiting,
      );
      if (el === undefined) return undefined;
      return { kind: "array", element: el! };
    }
    if (t.args.length === 0 && !visiting.has(t.name)) {
      const decl = fshTypes.get(t.name) ?? tsTypes.get(t.name);
      if (decl !== undefined) {
        const d: Ref<TypeDecl> = decl!;
        visiting.add(t.name);
        let res: EquivType | undefined = undefined;
        if (d.kind === "alias") {
          res = resolveEquivType(d.type, fshTypes, tsTypes, false, visiting);
        } else {
          res = resolveObjectMembers(d.members, fshTypes, tsTypes, visiting);
        }
        visiting.delete(t.name);
        return res;
      }
    }
    return undefined;
  }
  if (t.kind === "array") {
    const el = resolveEquivType(t.element, fshTypes, tsTypes, false, visiting);
    if (el === undefined) return undefined;
    return { kind: "array", element: el! };
  }
  if (t.kind === "operator" && t.op === "readonly") {
    return resolveEquivType(t.type, fshTypes, tsTypes, false, visiting);
  }
  if (t.kind === "object") {
    return resolveObjectMembers(t.members, fshTypes, tsTypes, visiting);
  }
  if (t.kind === "union" && t.types.length === 2) {
    const a: Ref<TypeNode> = t.types[0]!;
    const b: Ref<TypeNode> = t.types[1]!;
    if (a.kind === "ref" && a.name === "null") {
      const inner = resolveEquivType(b, fshTypes, tsTypes, false, visiting);
      return inner === undefined
        ? undefined
        : { kind: "nullable", inner: inner! };
    }
    if (b.kind === "ref" && b.name === "null") {
      const inner = resolveEquivType(a, fshTypes, tsTypes, false, visiting);
      return inner === undefined
        ? undefined
        : { kind: "nullable", inner: inner! };
    }
  }
  return undefined;
}

function resolveObjectMembers(
  members: Ref<TypeMember[]>,
  fshTypes: Ref<Map<string, TypeDecl>>,
  tsTypes: Ref<Map<string, TypeDecl>>,
  visiting: Mut<Set<string>>,
): EquivType | undefined {
  let fields: EquivField[] = [];
  for (const m of members) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.type === undefined
    )
      return undefined;
    const ft = resolveEquivType(m.type!, fshTypes, tsTypes, false, visiting);
    if (ft === undefined) return undefined;
    fields.push({ name: m.name as string, type: ft!, optional: m.optional });
  }
  return { kind: "object", fields };
}

function equivTypeToFish(t: Ref<EquivType>): string {
  switch (t.kind) {
    case "int":
      return t.fishType;
    case "float":
      return t.fishType;
    case "string":
      return "string";
    case "boolean":
      return "boolean";
    case "null":
      return "null";
    case "array":
      return `(${equivTypeToFish(t.element)})[]`;
    case "nullable":
      return `(${equivTypeToFish(t.inner)} | null)`;
    case "object": {
      let parts: string[] = [];
      for (const f of t.fields) {
        const opt = f.optional ? "?" : "";
        parts.push(
          `${JSON.stringify(f.name)}${opt}: ${equivTypeToFish(f.type)}`,
        );
      }
      return `{ ${parts.join("; ")} }`;
    }
  }
}

// Deterministic xorshift64* PRNG so generated inputs are reproducible for a given seed.
type Rng = { state: u64 };

function hashSeed(base: u64, tag: string): u64 {
  let h: u64 = base ^ 0x9e3779b97f4a7c15;
  for (let i: usize = 0; i < tag.length; i++) {
    h ^= tag.charCodeAt(i) as u64;
    h ^= h << 13;
    h ^= h >> 7;
    h ^= h << 17;
  }
  return h === 0 ? 0x2545f4914f6cdd1d : h;
}

function nextU64(rng: Mut<Rng>): u64 {
  let x = rng.state;
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  rng.state = x === 0 ? 0x2545f4914f6cdd1d : x;
  return rng.state;
}

function nextRange(rng: Mut<Rng>, bound: u64): u64 {
  if (bound <= 1) return 0;
  return nextU64(rng) % bound;
}

const EDGE_STRINGS: string[] = [
  "",
  "abc",
  "hello world",
  "0",
  "  trim  ",
  "UPPER_lower-123",
  "a\nb",
];

const ALPHABET =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-";

function generateValue(
  t: Ref<EquivType>,
  caseIdx: usize,
  rng: Mut<Rng>,
  depth: usize,
): JsonVal {
  switch (t.kind) {
    case "null":
      return { kind: "null" };
    case "boolean":
      if (caseIdx === 0) return { kind: "bool", value: false };
      if (caseIdx === 1) return { kind: "bool", value: true };
      return { kind: "bool", value: nextRange(rng, 2) === 1 };
    case "int": {
      const minVal: i64 = !t.signed
        ? 0
        : t.bits === 8
          ? -128
          : t.bits === 16
            ? -1000
            : -1000;
      const maxVal: i64 = t.bits === 8 ? (t.signed ? 127 : 255) : 1000;
      if (caseIdx === 0) return { kind: "int", value: 0 };
      if (caseIdx === 1) return { kind: "int", value: t.signed ? -1 : 1 };
      if (caseIdx === 2) return { kind: "int", value: 1 };
      if (caseIdx === 3) return { kind: "int", value: 42 };
      if (caseIdx === 4) return { kind: "int", value: t.signed ? -100 : 100 };
      const span = (maxVal - minVal + 1) as u64;
      const v = minVal + (nextRange(rng, span) as i64);
      return { kind: "int", value: v };
    }
    case "float": {
      if (caseIdx === 0) return { kind: "int", value: 0 };
      if (caseIdx === 1) return { kind: "int", value: -1 };
      if (caseIdx === 2) return { kind: "int", value: 1 };
      if (caseIdx === 3) return { kind: "float", value: 0.5 };
      if (caseIdx === 4) return { kind: "float", value: -2.25 };
      // Exact quarter-increments avoid noisy binary-to-decimal rounding artifacts.
      const quarters = (nextRange(rng, 801) as i64) - 400;
      if (quarters % 4 === 0) return { kind: "int", value: quarters / 4 };
      return { kind: "float", value: (quarters as f64) / 4.0 };
    }
    case "string": {
      if (caseIdx < EDGE_STRINGS.length)
        return { kind: "string", value: EDGE_STRINGS[caseIdx]! };
      const len = nextRange(rng, 13) as usize;
      let s = "";
      for (let i: usize = 0; i < len; i++) {
        const idx = nextRange(rng, ALPHABET.length as u64) as usize;
        s += ALPHABET.slice(idx as i64, (idx + 1) as i64);
      }
      return { kind: "string", value: s };
    }
    case "nullable": {
      if (caseIdx === 0) return { kind: "null" };
      if (caseIdx > 2 && nextRange(rng, 4) === 0) return { kind: "null" };
      return generateValue(t.inner, caseIdx, rng, depth + 1);
    }
    case "array": {
      if (depth >= 3 || caseIdx === 0) return { kind: "array", items: [] };
      const len: usize =
        caseIdx === 1
          ? 1
          : caseIdx === 2
            ? 2
            : caseIdx === 3
              ? 3
              : (nextRange(rng, 6) as usize);
      let items: JsonVal[] = [];
      for (let i: usize = 0; i < len; i++) {
        items.push(generateValue(t.element, caseIdx + i, rng, depth + 1));
      }
      return { kind: "array", items };
    }
    case "object": {
      let entries: JsonEntry[] = [];
      for (let i: usize = 0; i < t.fields.length; i++) {
        const f: Ref<EquivField> = t.fields[i]!;
        entries.push({
          key: f.name,
          value: generateValue(f.type, caseIdx + i, rng, depth + 1),
        });
      }
      return { kind: "object", entries };
    }
  }
}

function generateCases(
  params: Ref<EquivType[]>,
  samples: usize,
  seed: u64,
  fnName: string,
): JsonVal[][] {
  if (params.length === 0) return [[]];
  const count: usize = samples > 0 ? samples : 1;
  let rng: Rng = { state: hashSeed(seed, fnName) };
  let out: JsonVal[][] = [];
  for (let i: usize = 0; i < count; i++) {
    let args: JsonVal[] = [];
    for (const p of params) args.push(generateValue(p, i, rng, 0));
    out.push(args);
  }
  return out;
}

function jsonValToString(v: Ref<JsonVal>): string {
  switch (v.kind) {
    case "null":
      return "null";
    case "bool":
      return v.value ? "true" : "false";
    case "int":
      return `${v.value}`;
    case "float":
      return `${v.value}`;
    case "string":
      return JSON.stringify(v.value);
    case "array": {
      let parts: string[] = [];
      for (const el of v.items) parts.push(jsonValToString(el));
      return `[${parts.join(",")}]`;
    }
    case "object": {
      let parts: string[] = [];
      for (const e of v.entries)
        parts.push(`${JSON.stringify(e.key)}:${jsonValToString(e.value)}`);
      return `{${parts.join(",")}}`;
    }
  }
}

function argsTupleToJsonObject(args: Ref<JsonVal[]>): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < args.length; i++) {
    parts.push(`"a${i}":${jsonValToString(args[i]!)}`);
  }
  return `{${parts.join(",")}}`;
}

function formatArgsTuple(args: Ref<JsonVal[]>): string {
  let parts: string[] = [];
  for (const a of args) parts.push(jsonValToString(a));
  return `(${parts.join(", ")})`;
}

// Minimal JSON parser so Bun and Fish outputs can be compared structurally (order-independent
// object keys, numeric equivalence for 1 vs 1.0 and -0 vs 0).
type JsonParser = { text: string; pos: usize };

function skipWs(p: Mut<JsonParser>): void {
  while (p.pos < p.text.length) {
    const ch = p.text.charCodeAt(p.pos);
    if (ch === 32 || ch === 9 || ch === 10 || ch === 13) p.pos++;
    else break;
  }
}

function parseJsonString(p: Mut<JsonParser>): string | undefined {
  if (p.pos >= p.text.length || p.text.charCodeAt(p.pos) !== 34)
    return undefined;
  const start = p.pos;
  p.pos++;
  while (p.pos < p.text.length) {
    const ch = p.text.charCodeAt(p.pos);
    if (ch === 92) {
      p.pos += 2;
      continue;
    }
    if (ch === 34) {
      p.pos++;
      const raw = p.text.slice(start as i64, p.pos as i64);
      try {
        return JSON.parse<string>(raw);
      } catch (_e) {
        return undefined;
      }
    }
    p.pos++;
  }
  return undefined;
}

function parseJsonValue(p: Mut<JsonParser>): JsonVal | undefined {
  skipWs(p);
  if (p.pos >= p.text.length) return undefined;
  const ch = p.text.charCodeAt(p.pos);
  if (ch === 110) {
    // null
    if (p.text.slice(p.pos as i64, (p.pos + 4) as i64) === "null") {
      p.pos += 4;
      return { kind: "null" };
    }
    return undefined;
  }
  if (ch === 116) {
    // true
    if (p.text.slice(p.pos as i64, (p.pos + 4) as i64) === "true") {
      p.pos += 4;
      return { kind: "bool", value: true };
    }
    return undefined;
  }
  if (ch === 102) {
    // false
    if (p.text.slice(p.pos as i64, (p.pos + 5) as i64) === "false") {
      p.pos += 5;
      return { kind: "bool", value: false };
    }
    return undefined;
  }
  if (ch === 34) {
    const s = parseJsonString(p);
    return s === undefined ? undefined : { kind: "string", value: s! };
  }
  if (ch === 91) {
    // [
    p.pos++;
    skipWs(p);
    let items: JsonVal[] = [];
    if (p.pos < p.text.length && p.text.charCodeAt(p.pos) === 93) {
      p.pos++;
      return { kind: "array", items };
    }
    for (;;) {
      const el = parseJsonValue(p);
      if (el === undefined) return undefined;
      items.push(el!);
      skipWs(p);
      if (p.pos >= p.text.length) return undefined;
      const next = p.text.charCodeAt(p.pos);
      if (next === 44) {
        p.pos++;
        continue;
      }
      if (next === 93) {
        p.pos++;
        return { kind: "array", items };
      }
      return undefined;
    }
  }
  if (ch === 123) {
    // {
    p.pos++;
    skipWs(p);
    let entries: JsonEntry[] = [];
    if (p.pos < p.text.length && p.text.charCodeAt(p.pos) === 125) {
      p.pos++;
      return { kind: "object", entries };
    }
    for (;;) {
      skipWs(p);
      const key = parseJsonString(p);
      if (key === undefined) return undefined;
      skipWs(p);
      if (p.pos >= p.text.length || p.text.charCodeAt(p.pos) !== 58)
        return undefined;
      p.pos++;
      const val = parseJsonValue(p);
      if (val === undefined) return undefined;
      entries.push({ key: key!, value: val! });
      skipWs(p);
      if (p.pos >= p.text.length) return undefined;
      const next = p.text.charCodeAt(p.pos);
      if (next === 44) {
        p.pos++;
        continue;
      }
      if (next === 125) {
        p.pos++;
        return { kind: "object", entries };
      }
      return undefined;
    }
  }
  // number
  const start = p.pos;
  let isFloat = false;
  if (ch === 45) p.pos++;
  while (p.pos < p.text.length) {
    const c = p.text.charCodeAt(p.pos);
    if (c >= 48 && c <= 57) {
      p.pos++;
    } else if (c === 46 || c === 101 || c === 69 || c === 43 || c === 45) {
      isFloat = true;
      p.pos++;
    } else {
      break;
    }
  }
  if (p.pos === start) return undefined;
  const raw = p.text.slice(start as i64, p.pos as i64);
  if (!isFloat) {
    const iv = parseInt(raw, 10);
    if (iv !== null) return { kind: "int", value: iv! };
  }
  const fv = parseFloat(raw);
  if (fv === null) return undefined;
  return { kind: "float", value: fv! };
}

function parseJsonVal(text: string): JsonVal | undefined {
  let p: JsonParser = { text, pos: 0 };
  const val = parseJsonValue(p);
  if (val === undefined) return undefined;
  skipWs(p);
  if (p.pos !== p.text.length) return undefined;
  return val;
}

function jsonValEqual(a: Ref<JsonVal>, b: Ref<JsonVal>): boolean {
  if (a.kind === "int" && b.kind === "int") return a.value === b.value;
  if (
    (a.kind === "int" || a.kind === "float") &&
    (b.kind === "int" || b.kind === "float")
  ) {
    const af: f64 = a.kind === "int" ? (a.value as f64) : a.value;
    const bf: f64 = b.kind === "int" ? (b.value as f64) : b.value;
    if (af === bf) return true;
    const diff = af > bf ? af - bf : bf - af;
    return diff <= 1e-12;
  }
  if (a.kind !== b.kind) return false;
  switch (a.kind) {
    case "null":
      return true;
    case "bool":
      return b.kind === "bool" && a.value === b.value;
    case "string":
      return b.kind === "string" && a.value === b.value;
    case "array": {
      if (b.kind !== "array" || a.items.length !== b.items.length) return false;
      for (let i: usize = 0; i < a.items.length; i++)
        if (!jsonValEqual(a.items[i]!, b.items[i]!)) return false;
      return true;
    }
    case "object": {
      if (b.kind !== "object" || a.entries.length !== b.entries.length)
        return false;
      for (const ae of a.entries) {
        let matched = false;
        for (const be of b.entries) {
          if (be.key === ae.key) {
            if (!jsonValEqual(ae.value, be.value)) return false;
            matched = true;
            break;
          }
        }
        if (!matched) return false;
      }
      return true;
    }
    default:
      return false;
  }
}

function outputsAgree(tsLine: string, fishLine: string): boolean {
  if (tsLine.startsWith("err:") && fishLine.startsWith("err:")) return true;
  if (tsLine.startsWith("ok:") && fishLine.startsWith("ok:")) {
    const a = parseJsonVal(tsLine.slice(3));
    const b = parseJsonVal(fishLine.slice(3));
    if (a !== undefined && b !== undefined) return jsonValEqual(a!, b!);
    return tsLine.slice(3).trim() === fishLine.slice(3).trim();
  }
  return false;
}

function formatOutcome(line: string): string {
  if (line.startsWith("ok:")) return line.slice(3);
  if (line.startsWith("err:")) return `threw ${line.slice(4)}`;
  return line;
}

function relativeImport(fromDir: string, targetFile: string): string {
  let realFrom = fromDir;
  let realTarget = targetFile;
  try {
    realFrom = realpathSync(fromDir);
  } catch (_e) {}
  try {
    realTarget = realpathSync(targetFile);
  } catch (_e) {}
  const rel = relative(realFrom, realTarget);
  return rel.startsWith(".") ? rel : `./${rel}`;
}

function buildBunHarness(
  tsImport: string,
  testable: Ref<TestableFunc[]>,
  dir: string,
): string {
  let names: string[] = [];
  for (const fn of testable) names.push(fn.name);
  let lines: string[] = [
    `import { readFileSync, writeFileSync } from "fs";`,
    `import { ${names.join(", ")} } from ${JSON.stringify(tsImport)};`,
    ``,
    `function runCases(fn: (...args: any[]) => any, inFile: string, outFile: string, arity: number) {`,
    `  const raw = readFileSync(inFile, "utf8");`,
    `  const rows = raw.split("\\n").filter((l) => l.length > 0);`,
    `  const out: string[] = [];`,
    `  for (const row of rows) {`,
    `    const obj = JSON.parse(row);`,
    `    const args: any[] = [];`,
    `    for (let i = 0; i < arity; i++) args.push(obj["a" + i]);`,
    `    try {`,
    `      const v = fn(...args);`,
    `      out.push("ok:" + JSON.stringify(v === undefined ? null : v));`,
    `    } catch (e: any) {`,
    `      const msg = e instanceof Error ? e.message : String(e);`,
    `      out.push("err:" + msg.replace(/[\\r\\n]+/g, " "));`,
    `    }`,
    `  }`,
    `  writeFileSync(outFile, out.join("\\n") + "\\n");`,
    `}`,
    ``,
  ];
  for (let i: usize = 0; i < testable.length; i++) {
    const fn: Ref<TestableFunc> = testable[i]!;
    const inFile = join(dir, `in_${i}.jsonl`);
    const outFile = join(dir, `ts_${i}.jsonl`);
    lines.push(
      `runCases(${fn.name}, ${JSON.stringify(inFile)}, ${JSON.stringify(outFile)}, ${fn.params.length});`,
    );
  }
  return `${lines.join("\n")}\n`;
}

function buildFishHarness(
  fshImport: string,
  testable: Ref<TestableFunc[]>,
  dir: string,
): string {
  let names: string[] = [];
  for (const fn of testable) names.push(fn.name);
  let lines: string[] = [
    `import { readFileSync, writeFileSync } from "std:fs";`,
    `import { ${names.join(", ")} } from ${JSON.stringify(fshImport)};`,
    ``,
  ];

  for (let i: usize = 0; i < testable.length; i++) {
    const fn: Ref<TestableFunc> = testable[i]!;
    if (fn.params.length > 0) {
      let fields: string[] = [];
      for (let j: usize = 0; j < fn.params.length; j++) {
        fields.push(`a${j}: ${equivTypeToFish(fn.params[j]!)}`);
      }
      lines.push(`type __In_${i} = { ${fields.join("; ")} };`);
    }
    let callArgs: string[] = [];
    for (let j: usize = 0; j < fn.params.length; j++)
      callArgs.push(`__c.a${j}`);
    const callExpr = `${fn.name}(${callArgs.join(", ")})`;
    const inFile = join(dir, `in_${i}.jsonl`);
    const outFile = join(dir, `fish_${i}.jsonl`);

    lines.push(`/** @throws {IoError} */`);
    lines.push(`function __run_${i}(): void {`);
    if (fn.params.length === 0) {
      if (fn.throws) {
        lines.push(`  let __line = "";`);
        lines.push(`  try {`);
        lines.push(`    const __r = ${callExpr};`);
        lines.push(`    __line = "ok:" + JSON.stringify(__r);`);
        lines.push(`  } catch (e) {`);
        lines.push(
          `    const __msg = e instanceof Error ? e.message : "threw";`,
        );
        lines.push(`    __line = "err:" + __msg.replace(/[\\r\\n]+/g, " ");`);
        lines.push(`  }`);
        lines.push(
          `  writeFileSync(${JSON.stringify(outFile)}, __line + "\\n");`,
        );
      } else {
        lines.push(`  const __r = ${callExpr};`);
        lines.push(
          `  writeFileSync(${JSON.stringify(outFile)}, "ok:" + JSON.stringify(__r) + "\\n");`,
        );
      }
    } else {
      lines.push(
        `  const __rows = readFileSync(${JSON.stringify(inFile)}, "utf8").split("\\n").filter((l) => l.length > 0);`,
      );
      lines.push(`  let __out: string[] = [];`);
      lines.push(`  for (const __row of __rows) {`);
      lines.push(`    try {`);
      lines.push(`      const __c = JSON.parse<__In_${i}>(__row);`);
      lines.push(`      const __r = ${callExpr};`);
      lines.push(`      __out.push("ok:" + JSON.stringify(__r));`);
      lines.push(`    } catch (e) {`);
      lines.push(
        `      const __msg = e instanceof Error ? e.message : "threw";`,
      );
      lines.push(
        `      __out.push("err:" + __msg.replace(/[\\r\\n]+/g, " "));`,
      );
      lines.push(`    }`);
      lines.push(`  }`);
      lines.push(
        `  writeFileSync(${JSON.stringify(outFile)}, __out.join("\\n") + "\\n");`,
      );
    }
    lines.push(`}`);
    lines.push(``);
  }

  lines.push(`function main() {`);
  lines.push(
    `  const which = process.argv.length > 2 ? process.argv[2]! : "";`,
  );
  lines.push(`  try {`);
  for (let i: usize = 0; i < testable.length; i++) {
    lines.push(`    if (which === "" || which === "${i}") __run_${i}();`);
  }
  lines.push(`  } catch (e) {`);
  lines.push(`    console.error(e instanceof Error ? e.message : "io error");`);
  lines.push(`    process.exit(1);`);
  lines.push(`  }`);
  lines.push(`}`);
  return `${lines.join("\n")}\n`;
}

/** @throws {IoError} */
function testFilePair(
  relFile: string,
  tsPath: string,
  fshPath: string,
  bunPath: string,
  compiler: string,
  options: Ref<EquivOptions>,
): FileEquiv {
  let result: FileEquiv = {
    file: relFile,
    portFile: fshPath,
    functions: [],
  };

  let tsSrc = "";
  let fshSrc = "";
  try {
    tsSrc = readFileSync(tsPath, "utf8").replace(/^﻿/, "");
    fshSrc = readFileSync(fshPath, "utf8").replace(/^﻿/, "");
  } catch (e) {
    result.error = `couldn't read source files: ${e.message}`;
    return result;
  }

  let tsProgram: Stmt[] = [];
  let fshProgram: Stmt[] = [];
  try {
    let tsIds: { last: usize } = { last: 0 };
    tsProgram = parse(tsSrc, tsIds);
  } catch (e) {
    result.error = `couldn't parse TypeScript original: ${e.message}`;
    return result;
  }
  try {
    let fshIds: { last: usize } = { last: 0 };
    fshProgram = parse(fshSrc, fshIds);
  } catch (e) {
    result.error = `couldn't parse Fish port: ${e.message}`;
    return result;
  }

  const tsSummary = summarizeModule(tsSrc, tsProgram);
  const fshSummary = summarizeModule(fshSrc, fshProgram);
  const tsEffects = moduleEffects(tsProgram, tsSummary);
  const fshEffects = moduleEffects(fshProgram, fshSummary);

  let testable: TestableFunc[] = [];
  let testableResultIdx: usize[] = [];

  for (const name of fshSummary.funcOrder) {
    const fshFn = fshSummary.funcs.get(name)!;
    if (!fshFn.exported) continue;
    const tsFn = tsSummary.funcs.get(name);
    if (tsFn === undefined || !tsFn!.exported) continue;

    // Check purity / I/O / side effects / todo() in both TS and Fish.
    if (/\btodo\s*\(/.test(fshFn.bodyText)) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (body is todo())",
      });
      continue;
    }
    if (fshFn.isAsync || tsFn!.isAsync) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (I/O or side effects: async function)",
      });
      continue;
    }
    if (fshFn.isGenerator || tsFn!.isGenerator) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (generator function)",
      });
      continue;
    }
    if (fshFn.hasTypeParams || tsFn!.hasTypeParams) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (generic function)",
      });
      continue;
    }

    let hasMutParam = false;
    for (const p of fshFn.params) {
      if (p.type !== undefined && isMutParamType(p.type!)) {
        hasMutParam = true;
        break;
      }
    }
    if (hasMutParam) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (I/O or side effects: Mut parameter)",
      });
      continue;
    }

    const fshEff = fshEffects.get(name);
    if (fshEff !== undefined) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: `passed over (I/O or side effects: ${fshEff!})`,
      });
      continue;
    }
    const tsEff = tsEffects.get(name);
    if (tsEff !== undefined) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: `passed over (I/O or side effects: ${tsEff!})`,
      });
      continue;
    }

    if (fshFn.params.length !== tsFn!.params.length) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (parameter count differs)",
      });
      continue;
    }

    // Check return type (skip void or non-JSON-serializable return types).
    const retNode: Ref<TypeNode | undefined> =
      fshFn.returnType !== undefined ? fshFn.returnType : tsFn!.returnType;
    if (retNode !== undefined) {
      const rn: Ref<TypeNode> = retNode!;
      if (rn.kind === "ref" && rn.name === "void") {
        result.functions.push({
          name,
          status: "skip",
          tested: 0,
          reason: "passed over (void return type)",
        });
        continue;
      }
      let retVisiting = new Set<string>();
      if (
        resolveEquivType(
          rn,
          fshSummary.types,
          tsSummary.types,
          false,
          retVisiting,
        ) === undefined
      ) {
        result.functions.push({
          name,
          status: "skip",
          tested: 0,
          reason: "passed over (unsupported return type)",
        });
        continue;
      }
    }

    // Resolve parameter types.
    let paramTypes: EquivType[] = [];
    let unsupportedParam = false;
    for (let pi: usize = 0; pi < fshFn.params.length; pi++) {
      const fp: Ref<Param> = fshFn.params[pi]!;
      const tp: Ref<Param> = tsFn!.params[pi]!;
      if (fp.rest || tp.rest) {
        unsupportedParam = true;
        break;
      }
      const pNode: Ref<TypeNode | undefined> =
        fp.type !== undefined ? fp.type : tp.type;
      if (pNode === undefined) {
        unsupportedParam = true;
        break;
      }
      let visiting = new Set<string>();
      const resolved = resolveEquivType(
        pNode!,
        fshSummary.types,
        tsSummary.types,
        true,
        visiting,
      );
      if (resolved === undefined) {
        unsupportedParam = true;
        break;
      }
      paramTypes.push(resolved!);
    }
    if (unsupportedParam) {
      result.functions.push({
        name,
        status: "skip",
        tested: 0,
        reason: "passed over (unsupported parameter type)",
      });
      continue;
    }

    const cases = generateCases(
      paramTypes,
      options.samples,
      options.seed,
      name,
    );
    testableResultIdx.push(result.functions.length);
    result.functions.push({
      name,
      status: "pass",
      tested: 0,
    });
    testable.push({
      name,
      params: paramTypes,
      throws: fshFn.throws,
      cases,
    });
  }

  if (testable.length === 0) return result;

  const dir = scratchDir("fishc-equiv-");
  try {
    for (let i: usize = 0; i < testable.length; i++) {
      const fn: Ref<TestableFunc> = testable[i]!;
      let rows: string[] = [];
      for (const c of fn.cases) rows.push(argsTupleToJsonObject(c));
      writeFileSync(join(dir, `in_${i}.jsonl`), `${rows.join("\n")}\n`);
    }

    const tsImport = relativeImport(dir, tsPath);
    const fshImport = relativeImport(dir, fshPath);
    const bunScript = join(dir, "runner.ts");
    const fishScript = join(dir, "runner.fsh");
    const fishBin = join(dir, "runner");

    writeFileSync(bunScript, buildBunHarness(tsImport, testable, dir));
    writeFileSync(fishScript, buildFishHarness(fshImport, testable, dir));

    const decoder = new TextDecoder();
    const bunRun = spawnSync(bunPath, ["run", bunScript], { cwd: dir });
    if (bunRun.status !== 0) {
      const errText = decoder.decode(bunRun.stderr).trim();
      result.error = `Bun failed running TypeScript original: ${errText}`;
      for (const idx of testableResultIdx) {
        result.functions[idx]!.status = "error";
        result.functions[idx]!.reason = result.error;
      }
      return result;
    }

    const built = spawnSync(compiler, ["build", fishScript, "-o", fishBin], {
      cwd: dir,
    });
    if (built.status !== 0) {
      const errText = decoder.decode(built.stderr).trim();
      result.error = `failed to build Fish equivalence harness: ${errText}`;
      for (const idx of testableResultIdx) {
        result.functions[idx]!.status = "error";
        result.functions[idx]!.reason = result.error;
      }
      return result;
    }

    for (let i: usize = 0; i < testable.length; i++) {
      const fn: Ref<TestableFunc> = testable[i]!;
      const resIdx = testableResultIdx[i]!;
      const fishRun = spawnSync(fishBin, [`${i}`], { cwd: dir });
      if (fishRun.status !== 0) {
        const errText = decoder.decode(fishRun.stderr).trim();
        result.functions[resIdx]!.status = "fail";
        result.functions[resIdx]!.tested = fn.cases.length;
        result.functions[resIdx]!.failingInput =
          fn.cases.length > 0 ? formatArgsTuple(fn.cases[0]!) : "()";
        result.functions[resIdx]!.tsOutput = "completed";
        result.functions[resIdx]!.fishOutput =
          errText !== ""
            ? `exited ${fishRun.status ?? 1}: ${errText}`
            : `exited ${fishRun.status ?? 1}`;
        continue;
      }

      const tsOutPath = join(dir, `ts_${i}.jsonl`);
      const fishOutPath = join(dir, `fish_${i}.jsonl`);
      const tsLines: string[] = existsSync(tsOutPath)
        ? readFileSync(tsOutPath, "utf8")
            .split("\n")
            .filter((l) => l.length > 0)
        : [];
      const fishLines: string[] = existsSync(fishOutPath)
        ? readFileSync(fishOutPath, "utf8")
            .split("\n")
            .filter((l) => l.length > 0)
        : [];

      let failed = false;
      for (let k: usize = 0; k < fn.cases.length; k++) {
        const tsLine = k < tsLines.length ? tsLines[k]! : "<missing>";
        const fishLine = k < fishLines.length ? fishLines[k]! : "<missing>";
        if (!outputsAgree(tsLine, fishLine)) {
          result.functions[resIdx]!.status = "fail";
          result.functions[resIdx]!.tested = k + 1;
          result.functions[resIdx]!.failingInput = formatArgsTuple(
            fn.cases[k]!,
          );
          result.functions[resIdx]!.tsOutput = formatOutcome(tsLine);
          result.functions[resIdx]!.fishOutput = formatOutcome(fishLine);
          failed = true;
          break;
        }
      }
      if (!failed) {
        result.functions[resIdx]!.status = "pass";
        result.functions[resIdx]!.tested = fn.cases.length;
      }
    }
  } catch (e) {
    result.error = `equivalence run failed: ${e.message}`;
    for (const idx of testableResultIdx) {
      result.functions[idx]!.status = "error";
      result.functions[idx]!.reason = result.error;
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }

  return result;
}

// Runs equivalence tests across all non-test `.ts` / `.fsh` pairs under `dir` (with `.fsh` files
// resolved in `out` when given, else beside `.ts` in `dir`).
/** @throws {Error | IoError} */
export function equivPort(
  dir: string,
  out: string | undefined,
  compiler: string,
  options: EquivOptions = {
    samples: DEFAULT_EQUIV_SAMPLES,
    seed: DEFAULT_EQUIV_SEED,
  },
): EquivReport {
  const bun = which("bun");
  if (bun === null) {
    throw new Error(
      "equivalence tests need Bun to run the TypeScript original; install it so 'bun' is on PATH",
    );
  }

  let paths = sources(dir).filter((p) => !isTestFile(relative(dir, p)));
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

  let report: EquivReport = {
    files: paths.length,
    samples: options.samples,
    seed: options.seed,
    missingPort: [],
    results: [],
  };

  for (const tsPath of paths) {
    const rel = relative(dir, tsPath);
    const fshPath = resolve(
      join(out ?? dir, rel.replace(/\.(tsx|mts|ts)$/, ".fsh")),
    );
    if (!existsSync(fshPath)) {
      report.missingPort.push(rel);
      continue;
    }
    report.results.push(
      testFilePair(rel, tsPath, fshPath, bun!, compiler, options),
    );
  }

  return report;
}

export function equivPassed(r: Ref<EquivReport>): boolean {
  for (const f of r.results) {
    if (f.error !== undefined) return false;
    for (const fn of f.functions) {
      if (fn.status === "fail" || fn.status === "error") return false;
    }
  }
  return true;
}

function plural(n: usize, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

export function formatEquiv(r: Ref<EquivReport>): string {
  let passed: usize = 0;
  let failed: usize = 0;
  let skipped: usize = 0;
  let errored: usize = 0;
  for (const f of r.results) {
    if (f.error !== undefined && f.functions.length === 0) errored++;
    for (const fn of f.functions) {
      if (fn.status === "pass") passed++;
      else if (fn.status === "fail") failed++;
      else if (fn.status === "skip") skipped++;
      else errored++;
    }
  }
  const errNote = errored > 0 ? `, ${errored} errored` : "";
  let out: string[] = [
    `fishc port --equiv: ${plural(r.results.length, "file", "files")}, ${passed} passed, ${failed} failed, ${skipped} passed over${errNote} (seed ${r.seed}, ${plural(r.samples, "sample", "samples")})`,
  ];
  if (r.missingPort.length > 0) {
    out.push(
      `${plural(r.missingPort.length, "file", "files")} had no ported .fsh file: ${r.missingPort.join(", ")}`,
    );
  }
  for (const f of r.results) {
    const shown = relative(process.cwd(), f.portFile);
    if (f.error !== undefined && f.functions.length === 0) {
      out.push(`${shown}: error: ${f.error!}`);
      continue;
    }
    for (const fn of f.functions) {
      if (fn.status === "pass") {
        out.push(
          `${shown}: pass ${fn.name} (${plural(fn.tested, "input", "inputs")})`,
        );
      } else if (fn.status === "skip") {
        out.push(`${shown}: skip ${fn.name}: ${fn.reason ?? "passed over"}`);
      } else if (fn.status === "fail") {
        out.push(
          `${shown}: FAIL ${fn.name} (first disagreeing input #${fn.tested}):`,
        );
        out.push(`  input:  ${fn.failingInput ?? "()"}`);
        out.push(`  ts/bun: ${fn.tsOutput ?? "<missing>"}`);
        out.push(`  fish:   ${fn.fishOutput ?? "<missing>"}`);
      } else {
        out.push(
          `${shown}: error ${fn.name}: ${fn.reason ?? "equivalence error"}`,
        );
      }
    }
  }
  return out.join("\n");
}
