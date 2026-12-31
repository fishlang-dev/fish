import { CompileError } from "./diag.fsh";
import { nextId, Rewrites, walkWhile, type Ids } from "./nodes.fsh";
import type {
  Expr,
  Span,
  Specifier,
  Stmt,
  TupleElement,
  TypeMember,
  TypeNode,
} from "./parser.fsh";
import { cloneExpr, cloneTypeNode, rebuiltStmts } from "./rebuild.fsh";

// Zod schemas as Fish types. In a file importing `z` from "zod", each schema built on `z` is
// lowered, before the file's imports are resolved, to `new ZodType<T>()` of std:zod, with T the
// type the schema describes, so `S.parse(text)` is `JSON.parse<T>(text)`; `z.infer<X>` becomes
// `ZodInfer<X>`. Zod's length and range checks become refinement types.

const I64_MIN = -(1n << 63n);
const I64_MAX = (1n << 63n) - 1n;
const CONSTRUCTORS =
  "string, number, boolean, bigint, null, literal, enum, array, object, union, tuple and record";

// A schema read so far: its type and the checks on it, kept apart until a modifier like
// `.array()` closes them into one type. `min` and `max` are lengths on a string and bounds on a
// number.
type Built = {
  type: TypeNode;
  base: "string" | "int" | "float" | "other";
  min?: bigint;
  max?: bigint;
  optional: boolean;
  nullable: boolean;
};

/** @throws {CompileError} */
export function lowerZod(ids: Mut<Ids>, statements: Mut<Stmt[]>): void {
  let z: string | undefined = undefined;
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind !== "import" || (s.module !== "zod" && s.module !== "std:zod"))
      continue;
    const name = zodName(s);
    if (name !== undefined) z = name;
    const by = stdImport(ids, s);
    statements[i] = by;
  }
  if (z === undefined) return;
  const name = z!;
  let rewrites = new Rewrites();
  let failure: CompileError | undefined = undefined;
  walkWhile({ of: "stmts", node: statements }, (n) => {
    if (failure !== undefined) return false;
    if (n.of === "typeNode") {
      const t = n.node;
      if (
        t.kind !== "ref" ||
        (t.name !== `${name}.infer` &&
          t.name !== `${name}.output` &&
          t.name !== `${name}.input`)
      )
        return true;
      let args: TypeNode[] = [];
      for (const a of t.args) args.push(cloneTypeNode(a));
      rewrites.replaceTypeNode(
        t,
        ref(ids, "ZodInfer", args, { start: t.start, end: t.end }),
      );
      return false;
    }
    if (n.of !== "expr") return true;
    const e = n.node;
    // `z.string().parse(text)`, `.safeParse(value)` and `.safeParseAsync(value)`
    // parse with the schema their callee is.
    if (
      !rooted(e, name) ||
      (e.kind === "call" &&
        e.callee.kind === "member" &&
        (e.callee.name === "parse" ||
          e.callee.name === "safeParse" ||
          e.callee.name === "safeParseAsync"))
    )
      return true;
    try {
      const at: Span = { start: e.start, end: e.end };
      const built = schemaOf(ids, e, name);
      const type = closed(ids, built, at);
      rewrites.replaceAt(e.id, {
        id: nextId(ids),
        kind: "new",
        callee: {
          id: nextId(ids),
          kind: "ident",
          name: "ZodType",
          start: at.start,
          end: at.end,
        },
        typeArgs: [type],
        args: [],
        start: at.start,
        end: at.end,
      });
    } catch (err) {
      if (err instanceof CompileError) failure = err;
    }
    return false;
  });
  if (failure !== undefined) throw failure!;
  rebuiltStmts(statements, rewrites);
}

// The name an import from zod gives `z`, if it gives one.
function zodName(
  s: Ref<Extract<Stmt, { kind: "import" }>>,
): string | undefined {
  if (s.namespace !== undefined) return s.namespace;
  if (s.named !== undefined) {
    for (const sp of s.named!)
      if (sp.name === "z") return sp.alias !== undefined ? sp.alias : "z";
  }
  return s.default;
}

// An import from zod as one from std:zod, naming what the lowered schemas use in place of `z`.
function stdImport(
  ids: Mut<Ids>,
  s: Ref<Extract<Stmt, { kind: "import" }>>,
): Stmt {
  let named: Specifier[] = [];
  if (s.named !== undefined) {
    for (const sp of s.named!)
      if (sp.name !== "z")
        named.push({
          id: nextId(ids),
          name: sp.name,
          alias: sp.alias,
          typeOnly: sp.typeOnly,
          start: sp.start,
          end: sp.end,
        });
  }
  for (const used of ["ZodType", "ZodInfer"]) {
    if (
      !named.some(
        (sp) => (sp.alias !== undefined ? sp.alias : sp.name) === used,
      )
    )
      named.push({
        id: nextId(ids),
        name: used,
        alias: undefined,
        typeOnly: false,
        start: s.start,
        end: s.end,
      });
  }
  return {
    id: nextId(ids),
    kind: "import",
    typeOnly: false,
    defer: false,
    default: undefined,
    namespace: undefined,
    named,
    module: "std:zod",
    attributes: undefined,
    start: s.start,
    end: s.end,
  };
}

// Whether `e` is a chain of calls starting with a call on `z`, as `z.string().min(1)` is.
function rooted(e: Ref<Expr>, z: string): boolean {
  if (e.kind !== "call" || e.callee.kind !== "member") return false;
  const object: Ref<Expr> = e.callee.object;
  if (object.kind === "ident") return object.name === z;
  return rooted(object, z);
}

// `a` or `a.b`, as a dotted name, or undefined for any other expression.
function pathOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind !== "member") return undefined;
  const object = pathOf(e.object);
  return object === undefined ? undefined : `${object}.${e.name}`;
}

/** @throws {CompileError} */
function schemaOf(ids: Mut<Ids>, e: Ref<Expr>, z: string): Built {
  const at: Span = { start: e.start, end: e.end };
  const path = pathOf(e);
  if (path !== undefined && path !== z) {
    // A schema named, here or in another file: the type its `ZodType` holds.
    const query: TypeNode = {
      id: nextId(ids),
      kind: "query",
      target: ref(ids, path, [], at),
      start: at.start,
      end: at.end,
    };
    return plain(ref(ids, "ZodInfer", [query], at), "other");
  }
  if (e.kind !== "call" || e.callee.kind !== "member")
    throw new CompileError(
      "E1111",
      "a zod schema here is built with 'z', like 'z.string()', or names another schema",
      at.start,
      at.end,
    );
  const method = e.callee.name;
  const object: Ref<Expr> = e.callee.object;
  if (object.kind === "ident" && object.name === z)
    return made(ids, method, e.args, z, at);
  let built = schemaOf(ids, object, z);
  modify(ids, built, method, e.args, at);
  return built;
}

// What `z.<method>(args)` builds.
/** @throws {CompileError} */
function made(
  ids: Mut<Ids>,
  method: string,
  args: Ref<Expr[]>,
  z: string,
  at: Ref<Span>,
): Built {
  switch (method) {
    case "string":
      return plain(ref(ids, "string", [], at), "string");
    case "number":
      return plain(ref(ids, "f64", [], at), "float");
    case "boolean":
    case "bigint":
    case "null":
      return plain(ref(ids, method, [], at), "other");
    case "literal": {
      const value = literalArg(args, at);
      return plain(
        {
          id: nextId(ids),
          kind: "literal",
          value: cloneExpr(value),
          start: at.start,
          end: at.end,
        },
        "other",
      );
    }
    case "enum": {
      let types: TypeNode[] = [];
      for (const v of listArg(args, "enum", at)) {
        if (v.kind !== "string")
          throw new CompileError(
            "E1111",
            "'z.enum' takes an array of strings, like 'z.enum([\"a\", \"b\"])'",
            v.start,
            v.end,
          );
        types.push({
          id: nextId(ids),
          kind: "literal",
          value: cloneExpr(v),
          start: v.start,
          end: v.end,
        });
      }
      return plain(
        { id: nextId(ids), kind: "union", types, start: at.start, end: at.end },
        "other",
      );
    }
    case "array":
      return plain(
        {
          id: nextId(ids),
          kind: "array",
          element: inner(ids, oneArg(args, "array", at), z),
          start: at.start,
          end: at.end,
        },
        "other",
      );
    case "union": {
      let types: TypeNode[] = [];
      for (const v of listArg(args, "union", at)) types.push(inner(ids, v, z));
      return plain(
        { id: nextId(ids), kind: "union", types, start: at.start, end: at.end },
        "other",
      );
    }
    case "tuple": {
      let elements: TupleElement[] = [];
      for (const v of listArg(args, "tuple", at))
        elements.push({
          id: nextId(ids),
          name: undefined,
          optional: false,
          rest: false,
          type: inner(ids, v, z),
          start: v.start,
          end: v.end,
        });
      return plain(
        {
          id: nextId(ids),
          kind: "tuple",
          elements,
          start: at.start,
          end: at.end,
        },
        "other",
      );
    }
    case "record": {
      if (args.length !== 1 && args.length !== 2)
        throw new CompileError(
          "E1111",
          "'z.record' takes its values' schema, or its keys' and then its values', like 'z.record(z.string(), z.number())'",
          at.start,
          at.end,
        );
      const key =
        args.length === 2
          ? inner(ids, args[0]!, z)
          : ref(ids, "string", [], at);
      const value = inner(ids, args[args.length - 1]!, z);
      return plain(ref(ids, "Record", [key, value], at), "other");
    }
    case "object":
      return plain(objectOf(ids, oneArg(args, "object", at), z), "other");
    default:
      throw new CompileError(
        "E1111",
        `zod's 'z.${method}' has no Fish type yet; a schema is built from z's ${CONSTRUCTORS}`,
        at.start,
        at.end,
      );
  }
}

// `z.object({ ... })`'s shape as an object type, a field optional where its schema is.
/** @throws {CompileError} */
function objectOf(ids: Mut<Ids>, shape: Ref<Expr>, z: string): TypeNode {
  if (shape.kind !== "object")
    throw new CompileError(
      "E1111",
      "'z.object' takes an object literal of schemas, like 'z.object({ name: z.string() })'",
      shape.start,
      shape.end,
    );
  let members: TypeMember[] = [];
  for (const p of shape.props) {
    let field: [string, Built] | undefined = undefined;
    if (p.kind === "property" && typeof p.key === "string")
      field = [p.key, schemaOf(ids, p.value, z)];
    else if (p.kind === "shorthand") {
      const named: Expr = {
        id: nextId(ids),
        kind: "ident",
        name: p.name,
        start: p.start,
        end: p.end,
      };
      field = [p.name, schemaOf(ids, named, z)];
    }
    if (field === undefined)
      throw new CompileError(
        "E1111",
        "a field of 'z.object' is a name and its schema, like 'name: z.string()'",
        p.start,
        p.end,
      );
    const [key, built] = field!;
    const optional = built.optional;
    members.push({
      id: nextId(ids),
      kind: "property",
      name: key,
      optional,
      readonly: false,
      type: closed(ids, built, { start: p.start, end: p.end }),
      start: p.start,
      end: p.end,
    });
  }
  return {
    id: nextId(ids),
    kind: "object",
    members,
    start: shape.start,
    end: shape.end,
  };
}

// The type a schema written inside another stands for; an optional one outside an object may also
// be null.
/** @throws {CompileError} */
function inner(ids: Mut<Ids>, e: Ref<Expr>, z: string): TypeNode {
  let built = schemaOf(ids, e, z);
  if (built.optional) built.nullable = true;
  return closed(ids, built, { start: e.start, end: e.end });
}

// Applies `.<method>(args)` to a schema.
/** @throws {CompileError} */
function modify(
  ids: Mut<Ids>,
  built: Mut<Built>,
  method: string,
  args: Ref<Expr[]>,
  at: Ref<Span>,
): void {
  const numeric = built.base === "int" || built.base === "float";
  const text = built.base === "string";
  switch (method) {
    case "optional":
      built.optional = true;
      return;
    case "nullable":
      built.nullable = true;
      return;
    case "nullish":
      built.optional = true;
      built.nullable = true;
      return;
    case "array": {
      let optional = built.optional;
      const element = closed(ids, built, at);
      built.type = {
        id: nextId(ids),
        kind: "array",
        element,
        start: at.start,
        end: at.end,
      };
      built.base = "other";
      built.min = undefined;
      built.max = undefined;
      built.nullable = false;
      built.optional = optional;
      return;
    }
    case "int":
      if (built.base !== "float") break;
      built.type = ref(ids, "i64", [], at);
      built.base = "int";
      return;
    case "min":
    case "gte":
      if (!numeric && !text) break;
      built.min = intArg(args, method, at);
      return;
    case "max":
    case "lte":
      if (!numeric && !text) break;
      built.max = intArg(args, method, at);
      return;
    case "length":
      if (!text) break;
      built.min = intArg(args, method, at);
      built.max = built.min;
      return;
    case "nonempty":
      if (!text) break;
      built.min = 1n;
      return;
    case "nonnegative":
      if (!numeric) break;
      built.min = 0n;
      return;
    case "gt":
    case "lt":
    case "positive":
    case "negative": {
      if (!numeric) break;
      // A refinement's bounds are inclusive, so an exclusive one is said only of integers.
      if (built.base !== "int")
        throw new CompileError(
          "E1111",
          `zod's '.${method}' on a number that isn't '.int()' has no refinement type, whose bounds are inclusive; write '.min' or '.max'`,
          at.start,
          at.end,
        );
      if (method === "positive") built.min = 1n;
      else if (method === "negative") built.max = -1n;
      else if (method === "gt") built.min = intArg(args, method, at) + 1n;
      else built.max = intArg(args, method, at) - 1n;
      return;
    }
    default:
      break;
  }
  throw new CompileError(
    "E1111",
    `zod's '.${method}' has no Fish type here; a schema takes '.optional', '.nullable', '.nullish' and '.array', a string '.min', '.max', '.length' and '.nonempty', and a number '.int', '.min', '.max', '.gte', '.lte', '.nonnegative', and on integers '.gt', '.lt', '.positive' and '.negative'`,
    at.start,
    at.end,
  );
}

// A schema's type with its checks as refinements, and null when it is nullable.
function closed(ids: Mut<Ids>, built: Ref<Built>, at: Ref<Span>): TypeNode {
  let type = cloneTypeNode(built.type);
  if (built.min !== undefined || built.max !== undefined) {
    let types: TypeNode[] = [type];
    if (built.base === "string") {
      if (built.min !== undefined) {
        const n = int(ids, built.min!, at);
        types.push(ref(ids, "MinLength", [n], at));
      }
      if (built.max !== undefined) {
        const n = int(ids, built.max!, at);
        types.push(ref(ids, "MaxLength", [n], at));
      }
    } else {
      // ponytail: a one-sided bound on an f64 closes at i64's extremes, since Range's bounds are i64s.
      const least = int(
        ids,
        built.min !== undefined ? built.min! : I64_MIN,
        at,
      );
      const most = int(ids, built.max !== undefined ? built.max! : I64_MAX, at);
      types.push(ref(ids, "Range", [least, most], at));
    }
    type = {
      id: nextId(ids),
      kind: "intersection",
      types,
      start: at.start,
      end: at.end,
    };
  }
  if (!built.nullable) return type;
  return {
    id: nextId(ids),
    kind: "union",
    types: [type, ref(ids, "null", [], at)],
    start: at.start,
    end: at.end,
  };
}

function plain(
  type: TypeNode,
  base: "string" | "int" | "float" | "other",
): Built {
  return { type, base, optional: false, nullable: false };
}

function ref(
  ids: Mut<Ids>,
  name: string,
  args: TypeNode[],
  at: Ref<Span>,
): TypeNode {
  return {
    id: nextId(ids),
    kind: "ref",
    name,
    args,
    start: at.start,
    end: at.end,
  };
}

// An integer literal type, negative ones written as `-` applied, as the parser gives them.
function int(ids: Mut<Ids>, n: bigint, at: Ref<Span>): TypeNode {
  const magnitude: Expr = {
    id: nextId(ids),
    kind: "int",
    value: n < 0n ? -n : n,
    start: at.start,
    end: at.end,
  };
  const value: Expr =
    n < 0n
      ? {
          id: nextId(ids),
          kind: "unary",
          op: "-",
          operand: magnitude,
          start: at.start,
          end: at.end,
        }
      : magnitude;
  return {
    id: nextId(ids),
    kind: "literal",
    value,
    start: at.start,
    end: at.end,
  };
}

/** @throws {CompileError} */
function intArg(args: Ref<Expr[]>, method: string, at: Ref<Span>): bigint {
  if (args.length >= 1) {
    const a: Ref<Expr> = args[0]!;
    if (a.kind === "int") return a.value;
    if (a.kind === "unary" && a.op === "-" && a.operand.kind === "int")
      return -a.operand.value;
  }
  throw new CompileError(
    "E1111",
    `zod's '.${method}' takes an integer here, as a refinement's bounds and lengths are integers`,
    at.start,
    at.end,
  );
}

/** @throws {CompileError} */
function literalArg<A extends Lifetime>(
  args: Ref<Expr[], A>,
  at: Ref<Span>,
): Ref<Expr, A> {
  if (args.length === 1) {
    const a: Ref<Expr> = args[0]!;
    const negative =
      a.kind === "unary" &&
      a.op === "-" &&
      (a.operand.kind === "int" || a.operand.kind === "float");
    if (
      a.kind === "string" ||
      a.kind === "int" ||
      a.kind === "float" ||
      a.kind === "bool" ||
      a.kind === "bigint" ||
      negative
    )
      return a;
  }
  throw new CompileError(
    "E1111",
    "'z.literal' takes one string, number, bigint or boolean literal, like 'z.literal(\"admin\")'",
    at.start,
    at.end,
  );
}

/** @throws {CompileError} */
function oneArg<A extends Lifetime>(
  args: Ref<Expr[], A>,
  method: string,
  at: Ref<Span>,
): Ref<Expr, A> {
  if (args.length !== 1)
    throw new CompileError(
      "E1111",
      `'z.${method}' takes one argument`,
      at.start,
      at.end,
    );
  return args[0]!;
}

// The elements of `z.<method>([...])`'s array literal.
/** @throws {CompileError} */
function listArg(args: Ref<Expr[]>, method: string, at: Ref<Span>): Expr[] {
  const list = oneArg(args, method, at);
  if (list.kind !== "array")
    throw new CompileError(
      "E1111",
      `'z.${method}' takes an array literal of its options`,
      list.start,
      list.end,
    );
  let out: Expr[] = [];
  for (const v of list.elements) {
    if (v === undefined || v.kind === "spread")
      throw new CompileError(
        "E1111",
        `'z.${method}' takes an array literal of its options`,
        list.start,
        list.end,
      );
    out.push(cloneExpr(v));
  }
  return out;
}
