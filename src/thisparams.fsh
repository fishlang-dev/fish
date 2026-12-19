import type { Tables } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { nextId, Rewrites, walkWhile, type Ids } from "./nodes.fsh";
import type { Func, Param, Pattern, Stmt, TypeNode } from "./parser.fsh";
import {
  cloneFunc,
  cloneParam,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";

// A top-level function's `this` parameter, as in `function area(this: Shape)`, lowered before
// checking into its first ordinary parameter, under a name no source can write, and each `this`
// in its body reads that parameter. It borrows what it is given, as a method borrows its object,
// unless it is written `Ref<T>` or `Mut<T>`. `this: void` says the function reads no `this`, so
// it is dropped. Only `f.call`, `f.apply` and `f.bind` give the parameter its argument.
export const THIS_PARAM = "this-arg";

// Whether a function's parameters start with a lowered `this`.
export function takesThis(params: Ref<Param[]>): boolean {
  if (params.length === 0) return false;
  const p: Ref<Pattern> = params[0]!.pattern;
  return p.kind === "ident" && p.name === THIS_PARAM;
}

/** @throws {CompileError} */
export function lowerThisParams(
  tables: Mut<Tables>,
  program: Mut<Stmt[]>,
): void {
  let rewrites = new Rewrites();
  for (const s of program) {
    if (s.kind === "function") lowerOne(tables.ids, rewrites, s);
    else if (s.kind === "export" && s.body.kind === "function")
      lowerOne(tables.ids, rewrites, s.body);
  }
  rebuiltStmts(program, rewrites);
}

/** @throws {CompileError} */
function lowerOne(ids: Mut<Ids>, rewrites: Mut<Rewrites>, f: Ref<Func>): void {
  if (f.body === undefined || f.js !== undefined || f.params.length === 0)
    return;
  const first: Ref<Param> = f.params[0]!;
  const pattern: Ref<Pattern> = first.pattern;
  if (pattern.kind !== "ident" || pattern.name !== "this") return;
  if (first.type === undefined)
    throw catalogued(
      "E0104",
      "resolve.paramImplicitAny",
      ["this"],
      first.start,
      first.end,
    );
  const written: Ref<TypeNode> = first.type!;
  const isVoid =
    written.kind === "ref" &&
    written.name === "void" &&
    written.args.length === 0;
  let params: Param[] = [];
  if (!isVoid) {
    const lent =
      written.kind === "ref" &&
      (written.name === "Ref" || written.name === "Mut");
    const type: TypeNode = lent
      ? cloneTypeNode(written)
      : {
          id: nextId(ids),
          kind: "ref",
          name: "Ref",
          args: [cloneTypeNode(written)],
          start: written.start,
          end: written.end,
        };
    params.push({
      ...cloneParam(first),
      pattern: {
        id: pattern.id,
        kind: "ident",
        name: THIS_PARAM,
        start: pattern.start,
        end: pattern.end,
      },
      type,
    });
  }
  for (let i: usize = 1; i < f.params.length; i++)
    params.push(cloneParam(f.params[i]!));
  rewrites.replaceFunc(f, { ...cloneFunc(f), params });
  // An arrow reads the `this` around it; a nested function or class has its own.
  walkWhile({ of: "func", node: f }, (n) => {
    if (n.of === "func") return n.node.id === f.id;
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (n.of === "classNode" || n.of === "classMember") return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (n.of === "expr" && n.node.kind === "this")
      rewrites.replace(n.node, {
        id: n.node.id,
        kind: "ident",
        name: THIS_PARAM,
        start: n.node.start,
        end: n.node.end,
      });
    return true;
  });
}
