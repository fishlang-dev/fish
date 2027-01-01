// `fishc dts`: Fish's built-in names, the prelude and std's modules as one TypeScript declaration
// file, so tsc and editors check the TypeScript-subset parts of `.fsh` files against them. Std's
// declarations are printed from its own source with what TypeScript can't read in a declaration
// file taken off: bodies, initializers, defaults, decorators, `throws`, `async` and `function*`.

import { readText } from "std:comptime";
import { AST } from "./ast.fsh";
import type { CompileError } from "./diag.fsh";
import { nextId, type Ids } from "./ids.fsh";
import {
  parse,
  type ClassMember,
  type Modifier,
  type Param,
  type PropertyName,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { printOnce } from "./printer.fsh";
import { Rewrites, walk } from "./nodes.fsh";
import {
  cloneClassMember,
  cloneStmt,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import { STD_MODULES, stdModule, stdModuleNames } from "./std.fsh";
import { declares } from "./typings.fsh";

const BUILTINS = readText("src/std/builtins.d.ts");
// Std's source every program can name without an import, as std.fsh puts it together.
const GLOBALS = [
  readText("src/std/prelude.fsh"),
  readText("src/std/json-value.fsh"),
  readText("src/std/json-name.fsh"),
  AST,
  readText("src/std/ast-helpers.fsh"),
  readText("src/std/js-error.fsh"),
  readText("src/std/buffer.fsh"),
  readText("src/std/http2.fsh") + readText("src/std/http.fsh"),
  readText("src/std/fetch.fsh"),
  readText("src/std/url-core.fsh"),
  readText("src/std/url-lib.fsh"),
  readText("src/std/streams.fsh"),
  readText("src/std/html.fsh"),
  readText("src/std/tls.fsh"),
  readText("src/std/arena.fsh"),
  readText("src/std/binary.fsh"),
  readText("src/std/concurrent.fsh"),
  readText("src/std/broadcast.fsh"),
  readText("src/std/notify.fsh"),
  readText("src/std/wait-group.fsh"),
  readText("src/std/supervise.fsh"),
  readText("src/std/schedule.fsh"),
];

// Std's global names TypeScript's own lib declares already, which a second declaration clashes
// with, and the one std keeps for its own code.
const LEFT_OUT = [
  "Error",
  "TypeError",
  "AggregateError",
  "TextEncoder",
  "TextDecoder",
  "TemplateStringsArray",
  "ErrorOptions",
  "RangeError",
  "lastError",
];

// The whole fish.d.ts.
/** @throws {CompileError | Error} */
export function fishDeclarations(): string {
  let out = BUILTINS;
  for (const src of GLOBALS) out += `\n${declarationsIn(src, false)}`;
  for (const name of stdModuleNames()) {
    const body = declarationsIn(STD_MODULES[name]!, true);
    const indented = body
      .split("\n")
      .map((l) => (l === "" ? l : `  ${l}`))
      .join("\n");
    out += `\ndeclare module "std:${name}" {\n${indented}}\n`;
  }
  return out;
}

// `src`'s declarations, printed: in a module its imports, what it exports, and the types those
// name, kept private by an `export {}`; elsewhere its public names TypeScript's lib lacks, each
// made `declare`.
/** @throws {CompileError | Error} */
function declarationsIn(src: string, module: boolean): string {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  let named = new Set<string>();
  for (const s of program)
    if (s.kind === "exportNamed" && s.module === undefined)
      for (const sp of s.specifiers) named.add(sp.name);
  let local = new Set<string>();
  for (const s of program)
    for (const n of declares(s.kind === "export" ? s.body : s)) local.add(n);
  let kept: Stmt[] = [];
  for (const s of program) {
    // `export { Buffer }` re-exports a global, which a declaration file can't.
    if (
      module &&
      s.kind === "exportNamed" &&
      s.module === undefined &&
      !s.specifiers.every((sp) => local.has(sp.name))
    )
      continue;
    if (
      module &&
      (s.kind === "import" ||
        s.kind === "exportAll" ||
        s.kind === "exportNamed")
    ) {
      kept.push(cloneStmt(s));
      continue;
    }
    if (module && s.kind === "export") {
      const body = bare(s.body, module, ids);
      if (body !== undefined)
        kept.push({
          kind: "export",
          body,
          start: s.start,
          end: s.end,
          id: nextId(ids),
        });
      continue;
    }
    if (
      module &&
      !declares(s).some((n) => named.has(n)) &&
      s.kind !== "typeAlias" &&
      s.kind !== "interface" &&
      s.kind !== "class" &&
      s.kind !== "enum"
    )
      continue;
    // A global type std keeps for itself stays, as its public declarations may name it.
    const internal = s.kind === "function" || s.kind === "let";
    if (
      !module &&
      !declares(s).some(
        (n) =>
          (!internal || (!n.startsWith("__") && !n.startsWith("fsh_"))) &&
          !LEFT_OUT.includes(n),
      )
    )
      continue;
    if (!module && s.kind === "function" && s.body === undefined) continue;
    const body = bare(s, module, ids);
    if (body !== undefined)
      kept.push(
        module
          ? body
          : {
              kind: "declare",
              body,
              start: s.start,
              end: s.end,
              id: nextId(ids),
            },
      );
  }
  if (kept.length === 0) return "";
  withoutThrows(kept);
  const printed = printOnce(kept, src, [], ids)
    .split("\n")
    .map((l) => stdSpecifier(l))
    .join("\n");
  return module ? `${printed}export {};\n` : printed;
}

// A declaration with what a declaration file can't hold taken off, and `any` where it writes no
// type, or undefined for one that has no place there: a macro, a global std keeps for itself, a
// statement that declares nothing.
function bare(s: Ref<Stmt>, module: boolean, ids: Mut<Ids>): Stmt | undefined {
  let d = cloneStmt(s);
  switch (d.kind) {
    case "function":
      if (d.macro || (!module && d.name.startsWith("__"))) return undefined;
      if (d.returnType === undefined) d.returnType = anyType(d.start, ids);
      d.body = undefined;
      d.async = false;
      d.generator = false;
      d.throws = undefined;
      d.decorators = undefined;
      d.marks = undefined;
      d.blocking = undefined;
      d.hints = undefined;
      d.probe = undefined;
      d.weak = undefined;
      d.init = undefined;
      bareParams(d.params);
      return d;
    case "class": {
      d.decorators = [];
      d.marks = undefined;
      d.derives = undefined;
      let members: ClassMember[] = [];
      for (const m of d.members) {
        if (privateOrInternal(m)) continue;
        let copy = cloneClassMember(m);
        if (!bareMember(copy, members, ids)) continue;
        members.push(copy);
      }
      d.members = members;
      return d;
    }
    case "let":
      d.threadLocal = undefined;
      for (let i: usize = 0; i < d.declarations.length; i++) {
        d.declarations[i]!.init = undefined;
        if (d.declarations[i]!.type === undefined)
          d.declarations[i]!.type = anyType(d.start, ids);
      }
      return d;
    case "typeAlias":
      d.decorators = undefined;
      return d;
    case "interface":
      d.decorators = undefined;
      return d;
    case "enum":
      d.decorators = undefined;
      d.derives = undefined;
      return d;
    default:
      return undefined;
  }
}

// A function type's `throws`, which TypeScript can't read, taken off wherever one is written.
function withoutThrows(statements: Mut<Stmt[]>): void {
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: statements }, (n) => {
    if (
      n.of !== "typeNode" ||
      n.node.kind !== "function" ||
      n.node.throws === undefined
    )
      return;
    let copy = cloneTypeNode(n.node);
    if (copy.kind === "function") copy.throws = undefined;
    rewrites.replaceTypeNode(n.node, copy);
  });
  rebuiltStmts(statements, rewrites);
}

// `any`, for a declaration at `at` that writes no type.
function anyType(at: usize, ids: Mut<Ids>): TypeNode {
  return {
    kind: "ref",
    name: "any",
    args: [],
    start: at,
    end: at,
    id: nextId(ids),
  };
}

// Whether a member stays out: one with a private name, `private`, or a name std keeps for itself.
function privateOrInternal(m: Ref<ClassMember>): boolean {
  if (m.modifiers.includes("private")) return true;
  if (m.kind === "staticBlock") return true;
  if (
    m.kind !== "field" &&
    m.kind !== "method" &&
    m.kind !== "get" &&
    m.kind !== "set"
  )
    return false;
  const name: Ref<PropertyName> = m.name;
  return (
    typeof name === "string" && (name.startsWith("#") || name.startsWith("__"))
  );
}

// Takes off what a class member can't hold in a declaration file, moving a constructor's parameter
// properties out as fields onto `fields`. False for a member that has no place there.
function bareMember(
  m: Mut<ClassMember>,
  fields: Mut<ClassMember[]>,
  ids: Mut<Ids>,
): boolean {
  switch (m.kind) {
    case "field":
      m.decorators = [];
      m.marks = undefined;
      m.modifiers = signatureModifiers(m.modifiers);
      m.init = undefined;
      if (m.type === undefined) m.type = anyType(m.start, ids);
      return true;
    case "method":
      m.decorators = [];
      m.marks = undefined;
      m.modifiers = signatureModifiers(m.modifiers);
      m.body = undefined;
      m.generator = false;
      if (m.returnType === undefined) m.returnType = anyType(m.start, ids);
      m.throws = undefined;
      bareParams(m.params);
      return true;
    case "get":
    case "set":
      m.decorators = [];
      m.marks = undefined;
      m.modifiers = signatureModifiers(m.modifiers);
      m.body = undefined;
      m.throws = undefined;
      bareParams(m.params);
      return true;
    case "constructor":
      m.decorators = [];
      m.marks = undefined;
      m.body = undefined;
      m.throws = undefined;
      for (const p of m.params) {
        if (
          p.modifiers.length === 0 ||
          p.modifiers.includes("private") ||
          p.pattern.kind !== "ident"
        )
          continue;
        fields.push({
          kind: "field",
          name: p.pattern.name,
          optional: p.optional,
          definite: false,
          type: p.type === undefined ? undefined : cloneTypeNode(p.type!),
          init: undefined,
          modifiers: p.modifiers.filter(
            (x) => x === "readonly" || x === "protected" || x === "public",
          ),
          decorators: [],
          start: p.start,
          end: p.end,
          id: p.id,
        });
      }
      bareParams(m.params);
      return true;
    case "index":
      m.decorators = [];
      m.marks = undefined;
      return true;
    default:
      return false;
  }
}

// A member's modifiers without the ones a declaration file refuses.
function signatureModifiers(modifiers: Ref<Modifier[]>): Modifier[] {
  return modifiers.filter(
    (x) => x !== "async" && x !== "override" && x !== "accessor",
  );
}

// Parameters as a signature writes them: a default makes one optional, and the modifiers and
// decorators that mean something only to a body go.
function bareParams(params: Mut<Param[]>): void {
  for (let i: usize = 0; i < params.length; i++) {
    let p: Mut<Param> = params[i]!;
    if (p.default !== undefined) {
      p.default = undefined;
      if (!p.rest) p.optional = true;
    }
    p.modifiers = [];
    p.decorators = [];
    p.comptime = false;
  }
}

// An import or re-export line with its module named as `std:` names it, since the declaration
// file's modules are the `std:` ones.
function stdSpecifier(line: string): string {
  const at = line.lastIndexOf(' from "');
  if (
    at < 0 ||
    !(
      line.startsWith("import ") ||
      line.startsWith("export ") ||
      line.startsWith("}")
    )
  )
    return line;
  const start = at + (' from "'.length as i64);
  const end = line.indexOf('"', start);
  if (end < 0) return line;
  const name = stdModule(line.slice(start, end));
  return name === undefined
    ? line
    : `${line.slice(0, start)}std:${name}${line.slice(end)}`;
}
