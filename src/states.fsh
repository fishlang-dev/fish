// `@states type Door = Open | Closed`: a state machine over classes the file declares. Each of
// their methods returning a state is a transition, made to take its object over as
// `this: Own<this>`, so the old state is gone once a transition runs. A transition a state lacks
// is then a missing method, and `match` over the union checks its typed patterns cover it.
import { catalogued, CompileError } from "./diag.fsh";
import { nextId, type Ids } from "./ids.fsh";
import type {
  ClassMember,
  ClassNode,
  Expr,
  Param,
  Pattern,
  Span,
  Stmt,
  TypeAlias,
  TypeNode,
} from "./parser.fsh";

type ClassStmt = ClassNode & { kind: "class" };

function statesError(key: string, args: string[], at: Ref<Span>): CompileError {
  return catalogued("E1126", key, args, at.start, at.end);
}

function isStates(d: Ref<Expr>): boolean {
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  return callee.kind === "ident" && callee.name === "states";
}

function marked(decorators: Ref<Expr[] | undefined>): boolean {
  return decorators !== undefined && decorators.some((d) => isStates(d));
}

// Where `@states` is written among a declaration's decorators.
function statesAt(decorators: Ref<Expr[] | undefined>): Span {
  for (const d of decorators!)
    if (isStates(d)) return { start: d.start, end: d.end };
  return { start: 0, end: 0 };
}

function declaration(s: Ref<Stmt>): Ref<Stmt> {
  return s.kind === "export" ? s.body : s;
}

// Whether the file has a `states` of its own, a macro it declares or a name it imports, which its
// decorators then mean.
function ownsStates(statements: Ref<Stmt[]>): boolean {
  for (const s of statements) {
    const d = declaration(s);
    if (d.kind === "function" && d.name === "states") return true;
    if (
      s.kind === "import" &&
      s.named !== undefined &&
      s.named.some((n) => (n.alias ?? n.name) === "states")
    )
      return true;
  }
  return false;
}

// The state names of each `@states` alias in the file, the alias's own name with them, after
// refusing one that isn't a union of classes the file declares.
/** @throws {CompileError} */
function stateNames(statements: Ref<Stmt[]>): string[] {
  let classes: string[] = [];
  for (const s of statements) {
    const d = declaration(s);
    if (d.kind === "class" && d.name !== undefined) classes.push(d.name!);
  }
  let names: string[] = [];
  for (const s of statements) {
    const d = declaration(s);
    if (d.kind === "class" && marked(d.decorators))
      throw statesError("states.target", [], statesAt(d.decorators));
    if (d.kind === "function" && marked(d.decorators))
      throw statesError("states.target", [], statesAt(d.decorators));
    if (d.kind !== "typeAlias" || !marked(d.decorators)) continue;
    if (d.decorators!.some((x) => isStates(x) && x.kind === "call"))
      throw statesError("states.arguments", [], statesAt(d.decorators));
    if (d.typeParams.length > 0)
      throw statesError("states.generic", [], {
        start: d.typeParams[0]!.start,
        end: d.typeParams[d.typeParams.length - 1]!.end,
      });
    const t: Ref<TypeNode> = d.type;
    if (t.kind !== "union")
      throw statesError("states.target", [], { start: t.start, end: t.end });
    for (const m of t.types) {
      if (m.kind !== "ref" || m.args.length > 0 || !classes.includes(m.name))
        throw statesError("states.member", [d.name], {
          start: m.start,
          end: m.end,
        });
      names.push(m.name);
    }
    names.push(d.name);
  }
  return names;
}

// Each `@states` alias in a file's statements, as the file loads: the decorator taken off, and
// each method of its classes that returns a state made to take its object over.
/** @throws {CompileError} */
export function lowerStates(ids: Mut<Ids>, statements: Mut<Stmt[]>): void {
  if (
    !statements.some((s) => {
      const d = declaration(s);
      return (
        (d.kind === "typeAlias" ||
          d.kind === "class" ||
          d.kind === "function") &&
        marked(d.decorators)
      );
    })
  )
    return;
  if (ownsStates(statements)) return;
  const names = stateNames(statements);
  let rest = statements.splice(0);
  while (rest.length > 0) statements.push(lowered(ids, rest.shift()!, names));
}

function lowered(ids: Mut<Ids>, s: Stmt, names: Ref<string[]>): Stmt {
  if (s.kind === "export") return { ...s, body: lowered(ids, s.body, names) };
  if (s.kind === "typeAlias") return unmarked(s);
  if (s.kind === "class" && s.name !== undefined && names.includes(s.name!))
    return transitions(ids, s, names);
  return s;
}

function unmarked(a: TypeAlias): TypeAlias {
  if (a.decorators === undefined) return a;
  const kept: Expr[] = a.decorators!.filter((d) => !isStates(d));
  return { ...a, decorators: kept.length > 0 ? kept : undefined };
}

function transitions(
  ids: Mut<Ids>,
  c: ClassStmt,
  names: Ref<string[]>,
): ClassStmt {
  let node = c;
  let members = node.members.splice(0);
  while (members.length > 0) {
    let m: ClassMember = members.shift()!;
    if (
      m.kind === "method" &&
      !m.modifiers.includes("static") &&
      !takesThis(m.params) &&
      m.returnType !== undefined &&
      namesState(m.returnType!, names)
    ) {
      m.params.unshift(ownThis(ids, { start: m.start, end: m.start }));
    }
    node.members.push(m);
  }
  return node;
}

// A written `this` parameter says how the method takes its object, which `@states` leaves alone.
function takesThis(params: Ref<Param[]>): boolean {
  if (params.length === 0) return false;
  const p: Ref<Pattern> = params[0]!.pattern;
  return p.kind === "ident" && p.name === "this";
}

// Whether a return type is a state, the union, one of several things it may give, or a Promise of one.
function namesState(t: Ref<TypeNode>, names: Ref<string[]>): boolean {
  if (t.kind === "union") return t.types.some((m) => namesState(m, names));
  if (t.kind !== "ref") return false;
  if (t.args.length === 0) return names.includes(t.name);
  return (
    t.name === "Promise" && t.args.length === 1 && namesState(t.args[0]!, names)
  );
}

// `this: Own<this>`, at the start of the method it is added to.
function ownThis(ids: Mut<Ids>, at: Span): Param {
  const self: TypeNode = {
    id: nextId(ids),
    kind: "ref",
    name: "this",
    args: [],
    start: at.start,
    end: at.end,
  };
  const own: TypeNode = {
    id: nextId(ids),
    kind: "ref",
    name: "Own",
    args: [self],
    start: at.start,
    end: at.end,
  };
  return {
    id: nextId(ids),
    pattern: {
      id: nextId(ids),
      kind: "ident",
      name: "this",
      start: at.start,
      end: at.end,
    },
    type: own,
    optional: false,
    rest: false,
    default: undefined,
    modifiers: [],
    decorators: [],
    comptime: false,
    start: at.start,
    end: at.end,
  };
}
