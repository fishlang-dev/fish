import { catalogued, type CompileError } from "./diag.fsh";
import type { Ids } from "./ids.fsh";
import type { Token } from "./lexer.fsh";
import {
  parseWithComments,
  type ClassMember,
  type Expr,
  type Param,
  type Pattern,
  type Specifier,
  type Stmt,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// A .ts file's JavaScript, for the JS engine: its types blanked out with spaces from Fish's own
// parse, as Node's type stripping does, so every line and column stays where it was written.
// Where TypeScript emits code of its own, so does this: an enum becomes the object tsc makes, a
// parameter property an assignment in its constructor, and an import whose names are only used
// as types is dropped, as tsc and Bun drop it.

// [start, end) replaced by `text`, or blanked keeping its line breaks.
type Edit = { start: usize; end: usize; text?: string };
// `values`: every name the file reads as a value. `typeNames`: top-level names that are only
// types, which an `export { ... }` leaves out.
// `refused`: the first form found that has no JavaScript form here, as the error it is.
type Erasure = {
  tokens: Token[];
  edits: Edit[];
  values: Set<string>;
  typeNames: Set<string>;
  src: string;
  refused?: CompileError;
};

/** @throws {CompileError} */
export function eraseTypes(src: string): string {
  let ids: Ids = { last: 0 };
  const parsed = parseWithComments(src, ids);
  let e: Erasure = {
    tokens: parsed.tokens,
    edits: [],
    values: new Set(),
    typeNames: new Set(),
    src,
  };
  for (const s of parsed.program) valuesIn({ of: "stmt", node: s }, e.values);
  topLevelTypes(parsed.program, e);
  for (const s of parsed.program) statement(s, e);
  if (e.refused !== undefined) throw e.refused!;
  return applied(src, e.edits);
}

// The text with its edits made, in order; an edit inside one already made is left out.
function applied(src: string, edits: Mut<Edit[]>): string {
  edits.sort((a, b) =>
    a.start !== b.start
      ? (a.start as i64) - (b.start as i64)
      : (a.end as i64) - (b.end as i64),
  );
  let out = "";
  let at: usize = 0;
  for (const edit of edits) {
    if (edit.start < at) continue;
    out += src.slice(at as i64, edit.start as i64);
    const was = src.slice(edit.start as i64, edit.end as i64);
    out +=
      edit.text !== undefined
        ? edit.text! + "\n".repeat(lineBreaks(was))
        : was.replace(/[^\r\n]/g, " ");
    at = edit.end;
  }
  return out + src.slice(at as i64);
}

function lineBreaks(text: string): usize {
  let n: usize = 0;
  for (const c of text) if (c === "\n") n++;
  return n;
}

function blank(start: usize, end: usize, e: Mut<Erasure>): void {
  if (end > start) e.edits.push({ start, end });
}

function replaced(
  start: usize,
  end: usize,
  text: string,
  e: Mut<Erasure>,
): void {
  e.edits.push({ start, end, text });
}

// The index of the first token starting at or after `offset`.
function tokenAt(e: Ref<Erasure>, offset: usize): usize {
  let lo: usize = 0;
  let hi = e.tokens.length;
  while (lo < hi) {
    const mid = lo + (hi - lo) / 2;
    if (e.tokens[mid]!.start < offset) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

// The start of the token before `offset`, the `:` or `<` that opens a type.
function startBefore(e: Ref<Erasure>, offset: usize): usize {
  const i = tokenAt(e, offset);
  return i > 0 ? e.tokens[i - 1]!.start : offset;
}

// The end of the first `text` token at or after `offset`, the `>` that closes type arguments.
function endOf(e: Ref<Erasure>, offset: usize, text: string): usize {
  for (let i = tokenAt(e, offset); i < e.tokens.length; i++)
    if (e.tokens[i]!.text === text && e.tokens[i]!.kind === "punct")
      return e.tokens[i]!.end;
  return offset;
}

function refuse(what: string, start: usize, end: usize, e: Mut<Erasure>): void {
  if (e.refused === undefined)
    e.refused = catalogued("E0901", "erase.unsupported", [what], start, end);
}

// The names the file reads as values: identifiers outside types, and shorthand properties.
function valuesIn(n: AnyNode, values: Mut<Set<string>>): void {
  if (n.of === "typeNode" || n.of === "typeParam") return;
  if (n.of === "expr" && n.node.kind === "ident") values.add(n.node.name);
  if (n.of === "objectProp" && n.node.kind === "shorthand")
    values.add(n.node.name);
  if (
    n.of === "stmt" &&
    n.node.kind === "exportNamed" &&
    n.node.module === undefined &&
    !n.node.typeOnly
  ) {
    for (const spec of n.node.specifiers)
      if (!spec.typeOnly) values.add(spec.name);
  }
  forEachChild(n, (c) => valuesIn(c, values));
}

// Whether a statement declares only types, writing no JavaScript.
function typeOnly(s: Ref<Stmt>): boolean {
  if (
    s.kind === "interface" ||
    s.kind === "typeAlias" ||
    s.kind === "declare" ||
    s.kind === "exportAsNamespace"
  )
    return true;
  if (s.kind === "function") return s.body === undefined;
  if (
    s.kind === "import" ||
    s.kind === "importEquals" ||
    s.kind === "exportNamed" ||
    s.kind === "exportAll"
  )
    return s.typeOnly;
  if (s.kind === "export") return typeOnly(s.body);
  if (s.kind === "namespace")
    return s.body === undefined || s.body!.every((b) => typeOnly(b));
  return false;
}

// The names a top-level statement declares, each with whether it is a value; `ambient` for
// what `declare` declares, which writes no JavaScript.
function declared(
  s: Ref<Stmt>,
  ambient: boolean,
  values: Ref<Set<string>>,
  out: Mut<[string, boolean][]>,
): void {
  switch (s.kind) {
    case "export":
      declared(s.body, ambient, values, out);
      return;
    case "interface":
    case "typeAlias":
      out.push([s.name, false]);
      return;
    case "declare":
      declared(s.body, true, values, out);
      return;
    case "function":
    case "enum":
      out.push([s.name, !ambient]);
      return;
    case "class":
      if (s.name !== undefined) out.push([s.name!, !ambient]);
      return;
    case "let":
      for (const d of s.declarations)
        if (d.target.kind === "ident") out.push([d.target.name, !ambient]);
      return;
    case "import":
      if (s.default !== undefined)
        out.push([s.default!, !s.typeOnly && values.has(s.default!)]);
      if (s.namespace !== undefined)
        out.push([s.namespace!, !s.typeOnly && values.has(s.namespace!)]);
      if (s.named !== undefined)
        for (const spec of s.named!)
          out.push([
            localName(spec),
            !s.typeOnly && !spec.typeOnly && values.has(localName(spec)),
          ]);
      return;
  }
}

function localName(spec: Ref<Specifier>): string {
  return spec.alias !== undefined ? spec.alias! : spec.name;
}

function topLevelTypes(program: Ref<Stmt[]>, e: Mut<Erasure>): void {
  let names: [string, boolean][] = [];
  for (const s of program) declared(s, false, e.values, names);
  let values = new Set<string>();
  for (const [name, value] of names) if (value) values.add(name);
  for (const [name, value] of names)
    if (!value && !values.has(name)) e.typeNames.add(name);
}

function visit(n: AnyNode, e: Mut<Erasure>): void {
  switch (n.of) {
    case "typeNode":
    case "typeParam":
      return;
    case "stmt":
      statement(n.node, e);
      return;
    case "expr":
      expression(n.node, e);
      return;
    case "param":
      param(n.node, e);
      return;
    case "declarator":
      if (n.node.type !== undefined)
        blank(n.node.target.end, n.node.type!.end, e);
      break;
    case "classMember":
      member(n.node, e);
      return;
    case "objectProp":
      if (n.node.kind === "method") {
        typeParams(n.node.typeParams, e);
        returnType(n.node.returnType, e);
      } else if (n.node.kind === "get" || n.node.kind === "set") {
        returnType(n.node.returnType, e);
      }
      break;
  }
  forEachChild(n, (c) => visit(c, e));
}

function children(s: Ref<Stmt>, e: Mut<Erasure>): void {
  forEachChild({ of: "stmt", node: s }, (c) => visit(c, e));
}

function statement(s: Ref<Stmt>, e: Mut<Erasure>): void {
  if (typeOnly(s)) {
    blank(s.start, s.end, e);
    return;
  }
  switch (s.kind) {
    case "importEquals":
      refuse("'import ... =' declarations", s.start, s.end, e);
      return;
    case "exportAssign":
      refuse("'export =' assignments", s.start, s.end, e);
      return;
    case "namespace":
      refuse("namespaces holding values", s.start, s.end, e);
      return;
    case "import":
      importStatement(s, e);
      return;
    case "exportNamed":
      exportNamed(s, e);
      return;
    case "export":
      if (s.body.kind === "enum") enumeration(s.body, e, s.start, s.end, true);
      else statement(s.body, e);
      return;
    case "enum":
      enumeration(s, e, s.start, s.end, false);
      return;
    case "function":
      typeParams(s.typeParams, e);
      returnType(s.returnType, e);
      break;
    case "class":
      classParts(s.decorators, s.typeParams, s.implements, s.start, e);
      break;
    case "try":
      if (s.param !== undefined && s.paramType !== undefined)
        blank(s.param!.end, s.paramType!.end, e);
      break;
    case "exportDefault":
      if (s.declaration !== undefined && typeOnly(s.declaration!)) {
        blank(s.start, s.end, e);
        return;
      }
      break;
  }
  children(s, e);
}

function expression(x: Ref<Expr>, e: Mut<Erasure>): void {
  switch (x.kind) {
    case "as":
    case "satisfies":
      blank(x.expr.end, x.end, e);
      break;
    case "nonNull":
      blank(x.end - 1, x.end, e);
      break;
    case "assertion":
      blank(x.start, x.expr.start, e);
      break;
    case "instantiation":
      blank(x.expr.end, x.end, e);
      break;
    case "call":
    case "new":
      typeArguments(x.typeArgs, e);
      break;
    case "tagged":
      typeArguments(x.typeArgs, e);
      break;
    case "function":
      typeParams(x.typeParams, e);
      returnType(x.returnType, e);
      break;
    case "arrow":
      typeParams(x.typeParams, e);
      returnType(x.returnType, e);
      break;
    case "class":
      classParts(x.decorators, x.typeParams, x.implements, x.start, e);
      break;
  }
  forEachChild({ of: "expr", node: x }, (c) => visit(c, e));
}

function typeArguments(args: Ref<TypeNode[]>, e: Mut<Erasure>): void {
  if (args.length === 0) return;
  blank(
    startBefore(e, args[0]!.start),
    endOf(e, args[args.length - 1]!.end, ">"),
    e,
  );
}

function typeParams(params: Ref<TypeParam[]>, e: Mut<Erasure>): void {
  if (params.length === 0) return;
  blank(
    startBefore(e, params[0]!.start),
    endOf(e, params[params.length - 1]!.end, ">"),
    e,
  );
}

function returnType(t: Ref<TypeNode | undefined>, e: Mut<Erasure>): void {
  if (t !== undefined) blank(startBefore(e, t!.start), t!.end, e);
}

// A class's `abstract`, type parameters and `implements`; decorators have no JavaScript the
// engine runs yet.
function classParts(
  decorators: Ref<Expr[]>,
  params: Ref<TypeParam[]>,
  implemented: Ref<TypeNode[]>,
  start: usize,
  e: Mut<Erasure>,
): void {
  if (decorators.length > 0)
    refuse("decorators", decorators[0]!.start, decorators[0]!.end, e);
  for (
    let i = tokenAt(e, start);
    i < e.tokens.length && e.tokens[i]!.text !== "class";
    i++
  ) {
    if (e.tokens[i]!.text === "abstract")
      blank(e.tokens[i]!.start, e.tokens[i]!.end, e);
  }
  typeParams(params, e);
  if (implemented.length > 0)
    blank(
      startBefore(e, implemented[0]!.start),
      implemented[implemented.length - 1]!.end,
      e,
    );
}

const TS_MODIFIERS = new Set([
  "public",
  "private",
  "protected",
  "readonly",
  "override",
  "declare",
  "abstract",
]);

// The first `count` tokens from `start`, the modifiers written there, blanked where only
// TypeScript has them.
function modifiers(e: Mut<Erasure>, start: usize, count: usize): void {
  let i = tokenAt(e, start);
  for (let k: usize = 0; k < count && i < e.tokens.length; k++) {
    if (TS_MODIFIERS.has(e.tokens[i]!.text))
      blank(e.tokens[i]!.start, e.tokens[i]!.end, e);
    i++;
  }
}

function member(m: Ref<ClassMember>, e: Mut<Erasure>): void {
  if (m.decorators.length > 0)
    refuse("decorators", m.decorators[0]!.start, m.decorators[0]!.end, e);
  const bodiless =
    m.kind === "index" ||
    ((m.kind === "method" ||
      m.kind === "get" ||
      m.kind === "set" ||
      m.kind === "constructor") &&
      m.body === undefined);
  if (
    bodiless ||
    m.modifiers.some((x) => x === "declare" || x === "abstract")
  ) {
    blank(m.start, m.end, e);
    return;
  }
  modifiers(e, m.start, m.modifiers.length);
  switch (m.kind) {
    case "field":
      if (m.type !== undefined) {
        const colon = tokenAt(e, m.type!.start) - 1;
        const marked =
          colon > 0 &&
          (e.tokens[colon - 1]!.text === "?" ||
            e.tokens[colon - 1]!.text === "!");
        blank(e.tokens[marked ? colon - 1 : colon]!.start, m.type!.end, e);
      }
      break;
    case "method":
      if (m.optional) {
        for (
          let i = tokenAt(e, m.start);
          i < e.tokens.length &&
          e.tokens[i]!.text !== "(" &&
          e.tokens[i]!.text !== "<";
          i++
        ) {
          if (e.tokens[i]!.text === "?")
            blank(e.tokens[i]!.start, e.tokens[i]!.end, e);
        }
      }
      typeParams(m.typeParams, e);
      returnType(m.returnType, e);
      break;
    case "get":
    case "set":
      returnType(m.returnType, e);
      break;
    case "constructor":
      parameterProperties(m.params, m.body!, m.start, e);
      break;
  }
  forEachChild({ of: "classMember", node: m }, (c) => visit(c, e));
}

// A constructor's parameter properties, assigned to `this` as its body starts, after its
// `super(...)` call when it begins with one, as tsc assigns them.
function parameterProperties(
  params: Ref<Param[]>,
  body: Ref<Stmt[]>,
  start: usize,
  e: Mut<Erasure>,
): void {
  let assigned = "";
  for (const p of params) {
    if (p.modifiers.length > 0 && p.pattern.kind === "ident")
      assigned += ` this.${p.pattern.name} = ${p.pattern.name};`;
  }
  if (assigned === "") return;
  const callsSuper = body.length > 0 && superCall(body[0]!);
  const after = params.length > 0 ? params[params.length - 1]!.end : start;
  const at = callsSuper ? body[0]!.end : endOf(e, after, "{");
  replaced(at, at, assigned, e);
}

function superCall(s: Ref<Stmt>): boolean {
  return (
    s.kind === "expr" &&
    s.expr.kind === "call" &&
    s.expr.callee.kind === "super"
  );
}

function param(p: Ref<Param>, e: Mut<Erasure>): void {
  if (p.decorators.length > 0)
    refuse("decorators", p.decorators[0]!.start, p.decorators[0]!.end, e);
  if (p.pattern.kind === "ident" && p.pattern.name === "this") {
    const next = tokenAt(e, p.end);
    const comma = next < e.tokens.length && e.tokens[next]!.text === ",";
    blank(p.start, comma ? e.tokens[next]!.end : p.end, e);
    return;
  }
  modifiers(e, p.start, p.modifiers.length);
  if (p.type !== undefined) blank(p.pattern.end, p.type!.end, e);
  else if (p.optional) blank(p.pattern.end, endOf(e, p.pattern.end, "?"), e);
  visitPattern(p.pattern, e);
  if (p.default !== undefined) expression(p.default!, e);
}

function visitPattern(p: Ref<Pattern>, e: Mut<Erasure>): void {
  forEachChild({ of: "pattern", node: p }, (c) => visit(c, e));
}

// An import with the names only used as types left out, or dropped when that leaves none; one
// importing nothing is kept for what running the module does.
function importStatement(
  s: Ref<Extract<Stmt, { kind: "import" }>>,
  e: Mut<Erasure>,
): void {
  const hasDefault = s.default !== undefined;
  const hasNamespace = s.namespace !== undefined;
  if (!hasDefault && !hasNamespace && s.named === undefined) return;
  let parts: string[] = [];
  let dropped = false;
  if (hasDefault) {
    if (e.values.has(s.default!)) parts.push(s.default!);
    else dropped = true;
  }
  if (hasNamespace) {
    if (e.values.has(s.namespace!)) parts.push(`* as ${s.namespace!}`);
    else dropped = true;
  }
  if (s.named !== undefined) {
    let kept: string[] = [];
    for (const spec of s.named!) {
      if (!spec.typeOnly && e.values.has(localName(spec)))
        kept.push(specifierText(spec));
      else dropped = true;
    }
    if (kept.length > 0) parts.push(`{ ${kept.join(", ")} }`);
  }
  if (!dropped) return;
  if (parts.length === 0) {
    blank(s.start, s.end, e);
    return;
  }
  const attributes =
    s.attributes !== undefined
      ? ` with ${e.src.slice(s.attributes!.start as i64, s.attributes!.end as i64)}`
      : "";
  replaced(
    s.start,
    s.end,
    `import ${parts.join(", ")} from ${JSON.stringify(s.module)}${attributes};`,
    e,
  );
}

function specifierText(spec: Ref<Specifier>): string {
  const name = /^[A-Za-z_$][\w$]*$/.test(spec.name)
    ? spec.name
    : JSON.stringify(spec.name);
  return spec.alias !== undefined ? `${name} as ${spec.alias!}` : name;
}

// An export list with its type-only names left out, or dropped when that leaves none.
function exportNamed(
  s: Ref<Extract<Stmt, { kind: "exportNamed" }>>,
  e: Mut<Erasure>,
): void {
  let kept: string[] = [];
  for (const spec of s.specifiers) {
    if (
      !spec.typeOnly &&
      (s.module !== undefined || !e.typeNames.has(spec.name))
    )
      kept.push(specifierText(spec));
  }
  if (kept.length === s.specifiers.length) return;
  if (kept.length === 0) {
    blank(s.start, s.end, e);
    return;
  }
  const from =
    s.module !== undefined ? ` from ${JSON.stringify(s.module!)}` : "";
  replaced(s.start, s.end, `export { ${kept.join(", ")} }${from};`, e);
}

// An enum as the object tsc makes of it: numeric members mapped both ways, string members one
// way, a member without a value one more than the one before.
function enumeration(
  s: Ref<Stmt>,
  e: Mut<Erasure>,
  start: usize,
  end: usize,
  exported: boolean,
): void {
  if (s.kind !== "enum") return;
  const name = s.name;
  let body = "";
  // The next member's value when it has none: a number while the values are known, else the
  // member before plus one.
  let known: bigint | undefined = 0n;
  let next = "0";
  for (const m of s.members) {
    const key = JSON.stringify(m.name);
    if (m.init === undefined) {
      const value = known !== undefined ? `${known!}` : next;
      body += ` ${name}[${name}[${key}] = ${value}] = ${key};`;
      if (known !== undefined) known = known! + 1n;
    } else if (m.init!.kind === "string" || m.init!.kind === "template") {
      body += ` ${name}[${key}] = ${e.src.slice(m.init!.start as i64, m.init!.end as i64)};`;
      known = undefined;
    } else {
      body += ` ${name}[${name}[${key}] = ${e.src.slice(m.init!.start as i64, m.init!.end as i64)}] = ${key};`;
      const init: Ref<Expr> = m.init!;
      known = init.kind === "int" ? init.value + 1n : undefined;
    }
    next = `${name}[${key}] + 1`;
  }
  replaced(
    start,
    end,
    `${exported ? "export " : ""}var ${name}; (function (${name}) {${body} })(${name} || (${name} = {}));`,
    e,
  );
}
