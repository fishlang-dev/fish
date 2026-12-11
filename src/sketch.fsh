import { readFileSync } from "std:fs";
import { relative } from "std:path";
import { locate } from "./diag.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type Param,
  type PropertyName,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { sources } from "./survey.fsh";

// `fishc survey --ownership`: the parameter modes a port would likely give each named function,
// read from its body's syntax alone. Stored or returned is owned, written through or changed in
// place is `Mut`, anything else `Ref`. A suggestion apart from the grade: the checker decides.

// `by` says what decided the mode, at `line`: "assigns", "calls", "stores", "returns" or "keeps"
// (a parameter property).
export type ParamMode = {
  name: string;
  mode: string;
  line?: usize;
  by?: string;
};
export type Twice = { name: string; line: usize };
export type Sketched = {
  file: string;
  name: string;
  line: usize;
  params: ParamMode[];
  twice: Twice[];
};
export type Sketch = {
  files: usize;
  unparsed: usize;
  functions: usize;
  params: usize;
  ref: usize;
  mut: usize;
  owned: usize;
  twice: usize;
  sketched: Sketched[];
};

// The methods that change an array, a Map or a Set in place, and those of them that keep an argument.
const MUTATORS = new Set([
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
]);
const KEEPERS = new Set(["push", "unshift", "splice", "set", "add"]);
const PRIMITIVES = new Set([
  "number",
  "string",
  "boolean",
  "bigint",
  "symbol",
  "null",
  "undefined",
  "void",
  "never",
]);
const CONSTANTS = new Set(["undefined", "NaN", "Infinity"]);

// A parameter's suggested borrow, by the span of its written type.
export type Typed = { start: usize; end: usize; mode: string };

type Found = {
  src: string;
  file: string;
  out: Sketched[];
  functions: usize;
  typed: Typed[];
};
// One body's walk: the parameters followed, where each is first changed and stored, how often each
// name is stored, and the names holding copies.
type Body = {
  names: Set<string>;
  changed: Map<string, [usize, string]>;
  stored: Map<string, [usize, string]>;
  stores: Map<string, usize>;
  twice: [string, usize][];
  copies: Set<string>;
};

export function sketch(dir: string): Sketch {
  let paths = sources(dir);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let found: Found = { src: "", file: "", out: [], functions: 0, typed: [] };
  let unparsed: usize = 0;
  for (const path of paths) {
    let program: Stmt[] = [];
    try {
      found.src = readFileSync(path, "utf8").replace(/^﻿/, "");
      let ids: { last: usize } = { last: 0 };
      program = parse(found.src, ids);
    } catch (_e) {
      unparsed++;
      continue;
    }
    found.file = relative(dir, path);
    find({ of: "stmts", node: program }, "", found);
  }
  let s: Sketch = {
    files: paths.length,
    unparsed,
    functions: found.functions,
    params: 0,
    ref: 0,
    mut: 0,
    owned: 0,
    twice: 0,
    sketched: [],
  };
  for (const f of found.out) {
    for (const p of f.params) {
      if (p.name === "this") continue;
      s.params++;
      if (p.mode === "Ref") s.ref++;
      else if (p.mode === "Mut") s.mut++;
      else s.owned++;
    }
    s.twice += f.twice.length;
  }
  s.sketched = found.out;
  return s;
}

// The `Ref` and `Mut` modes the sketch gives the parameters of `program`'s functions written with an
// array, tuple, object or named non-primitive type, and with no `?`, rest or default.
export function typedModes(src: string, program: Ref<Stmt[]>): Typed[] {
  let found: Found = { src, file: "", out: [], functions: 0, typed: [] };
  find({ of: "stmts", node: program }, "", found);
  return found.typed;
}

// Finds the named functions under `n`; `owner` is the class whose members these are.
function find(n: AnyNode, owner: string, f: Mut<Found>): void {
  let inner = owner;
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "function" && st.body !== undefined)
      sketchBody(
        f,
        st.name !== "" ? st.name : "default",
        st.start,
        st.params,
        { of: "stmts", node: st.body! },
        false,
      );
    else if (st.kind === "class")
      inner = st.name !== undefined ? st.name! : "default";
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "class") inner = e.name !== undefined ? e.name! : "class";
  } else if (n.of === "classMember") memberBody(f, owner, n.node);
  else if (n.of === "declarator") {
    const d = n.node;
    const init: Ref<Expr | undefined> = d.init;
    if (d.target.kind === "ident" && init !== undefined) {
      if (init.kind === "function")
        sketchBody(
          f,
          d.target.name,
          d.start,
          init.params,
          { of: "stmts", node: init.body },
          false,
        );
      else if (init.kind === "arrow") {
        if (Array.isArray(init.body))
          sketchBody(
            f,
            d.target.name,
            d.start,
            init.params,
            { of: "stmts", node: init.body },
            false,
          );
        else
          sketchBody(
            f,
            d.target.name,
            d.start,
            init.params,
            { of: "expr", node: init.body },
            false,
          );
      }
    }
  } else if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "method")
      sketchBody(
        f,
        keyName(p.key),
        p.start,
        p.params,
        { of: "stmts", node: p.body },
        false,
      );
  }
  forEachChild(n, (c) => find(c, inner, f));
}

function memberBody(f: Mut<Found>, owner: string, m: Ref<ClassMember>) {
  const own = !m.modifiers.includes("static");
  if (m.kind === "method" && m.body !== undefined)
    sketchBody(
      f,
      `${owner}.${keyName(m.name)}`,
      m.start,
      m.params,
      { of: "stmts", node: m.body! },
      own,
    );
  else if (m.kind === "constructor" && m.body !== undefined)
    sketchBody(
      f,
      `${owner}.constructor`,
      m.start,
      m.params,
      { of: "stmts", node: m.body! },
      false,
    );
  else if ((m.kind === "get" || m.kind === "set") && m.body !== undefined)
    sketchBody(
      f,
      `${owner}.${m.kind} ${keyName(m.name)}`,
      m.start,
      m.params,
      { of: "stmts", node: m.body! },
      own,
    );
}

function keyName(k: Ref<PropertyName>): string {
  return typeof k === "string" ? k : "[computed]";
}

// Sketches one function; `receiver` follows `this` for a method that has one.
function sketchBody(
  f: Mut<Found>,
  name: string,
  start: usize,
  params: Ref<Param[]>,
  body: AnyNode,
  receiver: boolean,
) {
  f.functions++;
  let b: Body = {
    names: new Set<string>(),
    changed: new Map<string, [usize, string]>(),
    stored: new Map<string, [usize, string]>(),
    stores: new Map<string, usize>(),
    twice: [],
    copies: new Set<string>(),
  };
  let order: string[] = [];
  if (receiver) {
    b.names.add("this");
    order.push("this");
  }
  for (const p of params) {
    if (p.pattern.kind !== "ident" || p.pattern.name === "this") continue;
    const pname = p.pattern.name;
    if (copied(p.type, p.default)) {
      b.copies.add(pname);
      continue;
    }
    b.names.add(pname);
    order.push(pname);
    if (p.modifiers.length > 0) b.stored.set(pname, [p.start, "keeps"]);
  }
  events(body, b);
  let modes: ParamMode[] = [];
  for (const pname of order) {
    const stored = b.stored.get(pname);
    const changed = b.changed.get(pname);
    if (stored !== undefined)
      modes.push({
        name: pname,
        mode: "owned",
        line: locate(f.src, stored[0]).line,
        by: stored[1],
      });
    else if (changed !== undefined)
      modes.push({
        name: pname,
        mode: "Mut",
        line: locate(f.src, changed[0]).line,
        by: changed[1],
      });
    else if (pname !== "this") modes.push({ name: pname, mode: "Ref" });
  }
  for (const p of params) {
    const type: Ref<TypeNode | undefined> = p.type;
    if (
      p.pattern.kind !== "ident" ||
      p.optional ||
      p.rest ||
      p.default !== undefined ||
      type === undefined ||
      !borrowable(type)
    )
      continue;
    const pname = p.pattern.name;
    const mode = modes.find((m) => m.name === pname)?.mode;
    if (mode === "Ref" || mode === "Mut")
      f.typed.push({
        start: type.start,
        end: type.end,
        mode: mode === "Ref" ? "Ref" : "Mut",
      });
  }
  let twice: Twice[] = [];
  for (const [tname, at] of b.twice)
    twice.push({ name: tname, line: locate(f.src, at).line });
  if (modes.length > 0 || twice.length > 0)
    f.out.push({
      file: f.file,
      name,
      line: locate(f.src, start).line,
      params: modes,
      twice,
    });
}

function borrowable(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref")
    return !PRIMITIVES.has(t.name) && t.name !== "Ref" && t.name !== "Mut";
  return t.kind === "array" || t.kind === "tuple" || t.kind === "object";
}

// A type, or a default, a value copies by: a primitive, a literal, or a union of them.
function copied(
  type: Ref<TypeNode | undefined>,
  init: Ref<Expr | undefined>,
): boolean {
  if (type !== undefined) return primitiveType(type);
  return init !== undefined && primitiveValue(init);
}

function primitiveType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref") return t.args.length === 0 && PRIMITIVES.has(t.name);
  if (t.kind === "literal") return true;
  if (t.kind === "union") return t.types.every(primitiveType);
  return false;
}

function primitiveValue(e: Ref<Expr>): boolean {
  return (
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "bigint" ||
    e.kind === "string" ||
    e.kind === "bool" ||
    e.kind === "template"
  );
}

// Records what `n` does to the names followed, through callbacks but not nested named functions
// or classes, which are sketched on their own.
// ponytail: names only, so a callback parameter shadowing a followed name counts as that name;
// scopes tracked if that proves misleading.
function events(n: AnyNode, b: Mut<Body>): void {
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "function" || st.kind === "class") return;
    if (st.kind === "return" && st.value !== undefined)
      stored(b, st.value!, "returns", false);
    if (st.kind === "let")
      for (const d of st.declarations)
        if (d.target.kind === "ident" && copied(d.type, d.init))
          b.copies.add(d.target.name);
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "class") return;
    exprEvents(e, b);
  } else if (n.of === "objectProp" && n.node.kind === "method") return;
  forEachChild(n, (c) => events(c, b));
}

function exprEvents(e: Ref<Expr>, b: Mut<Body>) {
  if (e.kind === "assign") {
    const target: Ref<Expr> = e.target;
    if (target.kind === "member" || target.kind === "index") {
      changed(b, target, e.start, "assigns");
      if (e.op === "=") stored(b, e.value, "stores", true);
    }
  } else if (e.kind === "update") {
    const operand: Ref<Expr> = e.operand;
    if (operand.kind === "member" || operand.kind === "index")
      changed(b, operand, e.start, "assigns");
  } else if (e.kind === "unary") {
    const operand: Ref<Expr> = e.operand;
    if (
      e.op === "delete" &&
      (operand.kind === "member" || operand.kind === "index")
    )
      changed(b, operand, e.start, "assigns");
  } else if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "member" && MUTATORS.has(callee.name)) {
      changed(b, callee.object, e.start, "calls");
      if (KEEPERS.has(callee.name))
        for (const a of e.args) stored(b, a, "stores", true);
    }
  } else if (e.kind === "new") {
    const args: Ref<Expr[] | undefined> = e.args;
    if (args !== undefined) for (const a of args) stored(b, a, "stores", true);
  } else if (e.kind === "array") {
    for (const el of e.elements)
      if (el !== undefined) stored(b, el!, "stores", true);
  } else if (e.kind === "object") {
    for (const p of e.props) {
      if (p.kind === "property") stored(b, p.value, "stores", true);
      else if (p.kind === "shorthand")
        storedName(b, p.name, p.start, "stores", true);
    }
  }
}

// The name a member or index chain starts from, `this` included.
function rootName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "this") return "this";
  if (e.kind === "member" || e.kind === "index") return rootName(e.object);
  if (e.kind === "nonNull") return rootName(e.expr);
  return undefined;
}

function changed(b: Mut<Body>, target: Ref<Expr>, at: usize, by: string) {
  const name = rootName(target);
  if (name !== undefined && b.names.has(name!) && !b.changed.has(name!))
    b.changed.set(name!, [at, by]);
}

// A value put somewhere that keeps it; `counted` toward being stored twice.
function stored(
  b: Mut<Body>,
  v: Ref<Expr>,
  by: string,
  counted: boolean,
): void {
  if (v.kind === "ident") storedName(b, v.name, v.start, by, counted);
  else if (v.kind === "nonNull" || v.kind === "as" || v.kind === "satisfies")
    stored(b, v.expr, by, counted);
}

function storedName(
  b: Mut<Body>,
  name: string,
  at: usize,
  by: string,
  counted: boolean,
) {
  if (b.names.has(name) && !b.stored.has(name)) b.stored.set(name, [at, by]);
  if (!counted || b.copies.has(name) || CONSTANTS.has(name)) return;
  const n = (b.stores.get(name) ?? 0) + 1;
  b.stores.set(name, n);
  if (n === 2) b.twice.push([name, at]);
}

function plural(n: usize, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

function reason(p: Ref<ParamMode>): string {
  const line = p.line ?? 0;
  switch (p.by) {
    case "assigns":
      return `line ${line} writes through it`;
    case "calls":
      return `line ${line} changes it in place`;
    case "stores":
      return `line ${line} stores it`;
    case "returns":
      return `line ${line} returns it`;
    case "keeps":
      return "kept as a field";
    default:
      return "only read";
  }
}

export function formatSketch(s: Ref<Sketch>): string {
  let out = [
    `fishc survey --ownership: ${plural(s.functions, "function")}; ${plural(s.params, "parameter")}: ${s.ref} Ref, ${s.mut} Mut, ${s.owned} owned; ${plural(s.twice, "value")} stored twice`,
  ];
  out.push(
    "suggested from each body's writes, mutating calls and stores, apart from the grade; the checker decides",
  );
  if (s.unparsed > 0)
    out.push(
      `${plural(s.unparsed, "file")} of ${s.files} didn't parse and weren't sketched`,
    );
  for (const f of s.sketched) {
    out.push("");
    out.push(`${f.file}:${f.line} ${f.name}`);
    for (const p of f.params)
      out.push(
        `    ${p.name === "this" ? "this: Mut<this>" : `${p.name}: ${p.mode}`} - ${reason(p)}`,
      );
    for (const t of f.twice)
      out.push(
        `    ${t.name} stored twice - line ${t.line}; one place needs a clone or a shared value`,
      );
  }
  return out.join("\n");
}
