// `await import("./m")` with a literal path, resolved while compiling. Each one a declaration binds
// becomes a static import under names no program can write, and the names the declaration bound
// are renamed to them through its block, so the module is linked as a static import is. Any other
// `import()` is refused.
import { catalogued, CompileError } from "./diag.fsh";
import type { Declarator, Expr, Pattern, PropertyName, Specifier, Stmt } from "./parser.fsh";
import { forEachChild, nextId, nodeIdOf, Rewrites, walk, type AnyNode, type Ids } from "./nodes.fsh";
import { cloneStmt, rebuiltStmts } from "./rebuild.fsh";
import { Edits, headOf, namedOf, scopedWalk, withHead, type Scoping } from "./scoping.fsh";

// The `import()` a `const` or `let` declarator binds: awaited, its one argument a string, and its
// target a name or an object pattern of plain names. Gives the import's id and path.
export function boundImport(keyword: string, d: Ref<Declarator>): { id: usize; path: string } | undefined {
  if ((keyword !== "const" && keyword !== "let") || d.type !== undefined) return undefined;
  const init: Ref<Expr | undefined> = d.init;
  if (init === undefined || init.kind !== "unary" || init.op !== "await") return undefined;
  const call: Ref<Expr> = init.operand;
  if (call.kind !== "import" || call.args.length !== 1) return undefined;
  const first: Ref<Expr> = call.args[0]!;
  if (first.kind !== "string" || !bindable(d.target)) return undefined;
  return { id: call.id, path: first.value };
}

function bindable(p: Ref<Pattern>): boolean {
  if (p.kind === "ident") return true;
  return p.kind === "object" && p.rest === undefined && p.props.every((x) => typeof x.key === "string" && x.value.kind === "ident");
}

// The name a bound name is renamed to, and whether it stands for the module's namespace, which is
// reached only through its members.
type Bound = { alias: string; whole: boolean };

// The `import()` calls a file holds, the static imports made for those bound, and the renames
// of the names bound, as a walk over the file finds them.
class Lowering implements Scoping {
  imports: Stmt[] = [];
  bound: Set<usize> = new Set<usize>();
  dropped: Set<usize> = new Set<usize>();
  calls: { id: usize; path: string | undefined; start: usize; end: usize }[] = [];
  names: Map<string, Bound> = new Map<string, Bound>();
  edits: Edits = new Edits();
  ids: Ids = { last: 0 };
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return this.names.has(name);
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  fail(this: Mut<this>, name: string, start: usize, end: usize): boolean {
    if (this.failure === undefined) this.failure = catalogued("E0801", "namespaces.notValue", [name], start, end);
    return true;
  }

  // Every statement list, binding its dynamic imports and renaming their names through it.
  scan(this: Mut<this>, n: AnyNode): void {
    if (n.of === "expr" && n.node.kind === "import") {
      let path: string | undefined = undefined;
      if (n.node.args.length > 0) {
        const first: Ref<Expr> = n.node.args[0]!;
        if (first.kind === "string") path = first.value;
      }
      this.calls.push({ id: n.node.id, path, start: n.node.start, end: n.node.end });
    }
    if (n.of === "stmts") this.bindIn(n.node);
    forEachChild(n, (c) => this.scan(c));
  }

  bindIn(this: Mut<this>, list: Ref<Stmt[]>): void {
    let names = new Map<string, Bound>();
    for (const s of list) {
      if (s.kind !== "let") continue;
      for (const d of s.declarations) {
        const found = boundImport(s.keyword, d);
        if (found === undefined) continue;
        this.bound.add(found.id);
        this.dropped.add(d.id);
        const target: Ref<Pattern> = d.target;
        const index = this.imports.length;
        if (target.kind === "ident") {
          const alias = `${target.name}:${index}`;
          names.set(target.name, { alias, whole: true });
          this.imports.push(importStmt(this.ids, found.path, alias, undefined, d));
        } else if (target.kind === "object") {
          let named: Specifier[] = [];
          for (const p of target.props) {
            const value: Ref<Pattern> = p.value;
            const key: Ref<PropertyName> = p.key;
            if (value.kind !== "ident" || typeof key !== "string") continue;
            const alias = `${value.name}:${index}`;
            names.set(value.name, { alias, whole: false });
            named.push({ id: nextId(this.ids), name: `${key}`, alias, typeOnly: false, start: p.start, end: p.end });
          }
          this.imports.push(importStmt(this.ids, found.path, undefined, named, d));
        }
      }
    }
    if (names.size === 0) return;
    this.names = names;
    for (const s of list) scopedWalk(this, { of: "stmt", node: s }, new Set<string>());
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of === "expr" && x.node.kind === "member") {
      const object: Ref<Expr> = x.node.object;
      if (object.kind !== "ident" || hidden.has(object.name)) return false;
      const b = this.names.get(object.name);
      if (b === undefined || !b.whole) return false;
      this.edits.names.set(object.id, b.alias);
      return true;
    }
    if (x.of === "objectProp" && x.node.kind === "shorthand") {
      const p = x.node;
      const b = hidden.has(p.name) ? undefined : this.names.get(p.name);
      if (b === undefined) return false;
      if (b.whole) return this.fail(p.name, p.start, p.end);
      this.edits.shorthands.set(p.id, { name: b.alias, id: nextId(this.ids) });
      return true;
    }
    const name = namedOf(x);
    if (name === undefined) return false;
    const head = headOf(name);
    const b = hidden.has(head) ? undefined : this.names.get(head);
    if (b === undefined) return false;
    if (b.whole && x.of === "expr" && x.node.kind === "ident") return this.fail(head, x.node.start, x.node.end);
    this.edits.names.set(nodeIdOf(x) as usize, withHead(name, b.alias));
    return false;
  }
}

function importStmt(ids: Mut<Ids>, path: string, namespace: string | undefined, named: Specifier[] | undefined, at: Ref<Declarator>): Stmt {
  return { id: nextId(ids), kind: "import", typeOnly: false, defer: false, default: undefined, namespace, named, module: path, attributes: undefined, start: at.start, end: at.end };
}

// Lowers a file's bound dynamic imports to static ones at its top, and refuses every other
// `import()`: one with a computed path, and one not awaited and bound by a declaration.
/** @throws {CompileError} */
export function lowerDynamicImports(ids: Mut<Ids>, statements: Mut<Stmt[]>): void {
  let w = new Lowering();
  w.ids = { last: ids.last };
  w.scan({ of: "stmts", node: statements });
  ids.last = w.ids.last;
  if (w.failure !== undefined) throw w.failure;
  for (const c of w.calls) {
    if (w.bound.has(c.id)) continue;
    if (c.path === undefined) throw catalogued("E0801", "modules.dynamicPath", [], c.start, c.end);
    throw catalogued("E0801", "modules.dynamicUnbound", [c.path!], c.start, c.end);
  }
  if (w.imports.length === 0) return;
  rebuiltStmts(statements, w.edits);
  // Each declaration loses the declarators it bound, and one left with none is gone.
  const dropped = w.dropped;
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "stmt" || x.node.kind !== "let") return;
    const s = x.node;
    if (!s.declarations.some((d) => dropped.has(d.id))) return;
    let made = cloneStmt(s);
    if (made.kind === "let") made.declarations = made.declarations.filter((d) => !dropped.has(d.id));
    const empty = made.kind === "let" && made.declarations.length === 0;
    rewrites.replaceStmt(s, empty ? { id: nextId(ids), kind: "empty", start: s.start, end: s.end } : made);
  });
  rebuiltStmts(statements, rewrites);
  let imports = w.imports;
  while (imports.length > 0) statements.unshift(imports.pop()!);
}
