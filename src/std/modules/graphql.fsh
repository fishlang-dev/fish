// GraphQL, imported as std:graphql: classes marked @objectType are the schema's object types,
// their fields and methods its fields, and a Schema runs requests against a query root and an
// optional mutation root, as the GraphQL spec (October 2021) has them run.

// GraphQL's ID scalar, a string on the wire.
export type ID = string;

export class GqlArgDef {
  name: string = "";
  type: string = "";
  hasDefault: boolean = false;
  value: Json = null;
}

export class GqlFieldDef {
  name: string = "";
  type: string = "";
  description: string = "";
  args: GqlArgDef[] = [];
}

export class GqlTypeDef {
  name: string = "";
  kind: string = "OBJECT";
  description: string = "";
  fields: GqlFieldDef[] = [];
}

// The schema's types, the built-in scalars first, each object type added by its class.
export class GqlTypes {
  types: GqlTypeDef[] = [];

  constructor() {
    for (const n of ["Int", "Float", "String", "Boolean", "ID"]) {
      let t = new GqlTypeDef();
      t.name = n;
      t.kind = "SCALAR";
      this.types.push(t);
    }
  }

  has(this: Ref<this>, name: string): boolean {
    return this.kindOf(name) !== "";
  }

  // "SCALAR" or "OBJECT", or "" for a type the schema doesn't have.
  kindOf(this: Ref<this>, name: string): string {
    for (const t of this.types) if (t.name === name) return t.kind.clone();
    return "";
  }

  field(this: Ref<this>, type: string, name: string): GqlFieldDef | null {
    for (const t of this.types) {
      if (t.name !== type) continue;
      for (const f of t.fields) if (f.name === name) return f.clone();
    }
    return null;
  }

  // Starts an object type, which the fields and arguments added next belong to.
  object(this: Mut<this>, name: string, description: string) {
    let t = new GqlTypeDef();
    t.name = name;
    t.description = description;
    this.types.push(t);
  }

  add(this: Mut<this>, name: string, type: string, description: string) {
    let f = new GqlFieldDef();
    f.name = name;
    f.type = type;
    f.description = description;
    this.types[this.types.length - 1].fields.push(f);
  }

  // An argument of the field added last; its default given as JSON text, "" for none.
  arg(this: Mut<this>, name: string, type: string, value: string) {
    let a = new GqlArgDef();
    a.name = name;
    a.type = type;
    if (value.length > 0) {
      a.hasDefault = true;
      try {
        a.value = JSON.parse(value);
      } catch (e) {
        a.hasDefault = false;
      }
    }
    const last = this.types.length - 1;
    const field = this.types[last].fields.length - 1;
    this.types[last].fields[field].args.push(a);
  }
}

// What @objectType gives a class: its type registered into a schema's types, and a field
// resolved for a request.
export interface GqlObject {
  __gqlTypes(this: Ref<this>, reg: Mut<GqlTypes>): string;
  __gqlResolve(this: Ref<this>, f: Ref<GqlField>): Promise<GqlOut>;
}

// A field as a request asks for it: its name and its arguments, coerced to their types.
export class GqlField {
  name: string;
  args: Map<string, Json>;
  constructor(name: string, args: Map<string, Json>) {
    this.name = name;
    this.args = args;
  }
  arg(this: Ref<this>, name: string): Json {
    const v = this.args.get(name);
    if (v === undefined) return null;
    return v.clone();
  }
}

// What a resolver gave: a leaf's JSON, objects to resolve further, or an error.
export class GqlOut {
  leaf: Json = null;
  objs: Dyn<GqlObject>[] = [];
  list: boolean = false;
  failed: boolean = false;
  error: string = "";
}

// The helpers resolvers @objectType writes hand values to; generic so the conversion to Dyn
// happens outside a class's own async method, which the checker would take for self-recursion.
export function gqlLeaf<T>(v: Ref<T>): GqlOut {
  let o = new GqlOut();
  try {
    // ponytail: through JSON text, one line for any leaf type; a direct conversion per type if
    // leaf-heavy responses show up in profiles.
    o.leaf = JSON.parse(JSON.stringify(v));
  } catch (e) {
    return gqlFail(e.message);
  }
  return o;
}

export function gqlOne<T extends GqlObject>(v: T): GqlOut {
  let o = new GqlOut();
  o.objs.push(v);
  return o;
}

export function gqlMaybe<T extends GqlObject>(v: T | null): GqlOut {
  let o = new GqlOut();
  if (v !== null) o.objs.push(v);
  return o;
}

export function gqlMany<T extends GqlObject>(v: T[]): GqlOut {
  let o = new GqlOut();
  o.list = true;
  let xs = v;
  xs.reverse();
  while (xs.length > 0) o.objs.push(xs.pop()!);
  return o;
}

export function gqlManyMaybe<T extends GqlObject>(v: T[] | null): GqlOut {
  if (v === null) return new GqlOut();
  return gqlMany(v);
}

export function gqlFail(message: string): GqlOut {
  let o = new GqlOut();
  o.failed = true;
  o.error = message;
  return o;
}

// A member's GraphQL type and how its value reaches the executor: "leaf", or "one", "maybe",
// "many" or "manyMaybe" of the object type named by object.
class GqlShape {
  type: string = "";
  shape: string = "leaf";
  object: string = "";
}

function gqlScalarOf(name: string): string {
  if (name === "i8" || name === "i16" || name === "i32" || name === "i64" || name === "u8" || name === "u16" || name === "u32" || name === "u64" || name === "isize" || name === "usize") return "Int";
  if (name === "number" || name === "f64" || name === "f32") return "Float";
  if (name === "string") return "String";
  if (name === "boolean") return "Boolean";
  if (name === "ID") return "ID";
  return "";
}

function gqlIsNullType(t: Ref<AstType>): boolean {
  if (t.kind === "ref") return t.name === "null" || t.name === "undefined";
  if (t.kind === "literal") return t.value.kind === "null";
  return false;
}

const GQL_TYPES_HINT = ": fields are sized integers, number, string, boolean, ID, @objectType classes, arrays of these, or one of these or null";

// The GraphQL type of a member's Fish type; input says it is an argument's, which can't be an object.
function gqlShapeOf(t: Ref<AstType>, nullable: boolean, where: string, input: boolean): GqlShape {
  const bang = nullable ? "" : "!";
  if (t.kind === "union") {
    let inner: AstType | null = null;
    let others = 0;
    let nulls = 0;
    for (const u of t.types) {
      if (gqlIsNullType(u)) nulls++;
      else {
        others++;
        inner = u.clone();
      }
    }
    assert(others === 1 && nulls > 0 && inner !== null, "'" + where + "' has a type GraphQL can't carry yet" + GQL_TYPES_HINT);
    if (inner !== null) return gqlShapeOf(inner, true, where, input);
  }
  let element: AstType | null = null;
  if (t.kind === "array") element = t.element.clone();
  if (t.kind === "ref" && t.name === "Array" && t.args.length === 1) element = t.args[0].clone();
  if (element !== null) {
    const inner = gqlShapeOf(element, false, where, input);
    let s = new GqlShape();
    s.type = "[" + inner.type + "]" + bang;
    if (inner.shape === "leaf") return s;
    assert(inner.shape === "one", "'" + where + "' is a list of lists or of nullable objects, which GraphQL fields here can't give yet");
    s.shape = nullable ? "manyMaybe" : "many";
    s.object = inner.object;
    return s;
  }
  assert(t.kind === "ref" && t.args.length === 0, "'" + where + "' has a type GraphQL can't carry yet" + GQL_TYPES_HINT);
  let s = new GqlShape();
  if (t.kind !== "ref") return s;
  const scalar = gqlScalarOf(t.name);
  if (scalar.length > 0) {
    s.type = scalar + bang;
    return s;
  }
  assert(!input, "'" + where + "' is an object, which a GraphQL argument can't be yet: arguments are numbers, strings, booleans, ID, lists of these, or one of these or null");
  s.type = t.name + bang;
  s.shape = nullable ? "maybe" : "one";
  s.object = gqlText(t.name);
  return s;
}

function gqlUnwrapPromise(t: Ref<AstType>): AstType {
  if (t.kind === "ref" && t.name === "Promise" && t.args.length === 1) return t.args[0].clone();
  return t.clone();
}

// A parameter's literal default as JSON text, for the schema to show and fill in.
function gqlDefaultText(e: Ref<AstExpr>, where: string): string {
  if (e.kind === "int") return String(e.value);
  if (e.kind === "float") return String(e.value);
  if (e.kind === "string") return gqlQuote(e.value);
  if (e.kind === "bool") return e.value ? "true" : "false";
  if (e.kind === "null") return "null";
  if (e.kind === "unary" && e.op === "-") {
    const inner = e.operand.clone();
    if (inner.kind === "int" || inner.kind === "float") return "-" + gqlDefaultText(inner, where);
  }
  if (e.kind === "array" && e.elements.length === 0) return "[]";
  assert(false, "'" + where + "' has a default GraphQL can't show: a default is a literal number, string, boolean, null or []");
  return "";
}

// A field's, method's or getter's name, "" for a computed one.
function gqlMemberName(m: Ref<AstClassMember>): string {
  if (m.kind === "field" && typeof m.name === "string") return gqlText(m.name);
  if (m.kind === "method" && typeof m.name === "string") return gqlText(m.name);
  if (m.kind === "get" && typeof m.name === "string") return gqlText(m.name);
  return "";
}

function gqlModifier(ms: Ref<AstModifier[]>, x: string): boolean {
  for (const m of ms) if (m === x) return true;
  return false;
}

function gqlSeen(xs: Ref<string[]>, x: string): boolean {
  for (const s of xs) if (s === x) return true;
  return false;
}

// A string as comptime code copies one, as it has no string clone().
function gqlText(s: string): string {
  return s;
}

// A string as JSON writes it, as comptime code can't call JSON.stringify.
function gqlQuote(s: string): string {
  let out = "\"";
  for (const c of s) {
    if (c === "\"" || c === "\\") out += "\\" + c;
    else if (c === "\n") out += "\\n";
    else if (c === "\r") out += "\\r";
    else if (c === "\t") out += "\\t";
    else out += c;
  }
  return out + "\"";
}

function gqlString(s: string): AstExpr {
  return { kind: "string", value: s, start: 0, end: 0 };
}

function gqlDoc(doc: Ref<string | undefined>): string {
  if (doc === undefined) return "";
  return doc.trim();
}

// The statement handing a value to the executor, as its shape takes it. A field is read through
// this, so an object in it is cloned; a method's result is its own.
function gqlGive(shape: Ref<GqlShape>, value: AstExpr, borrowed: boolean): AstStmt {
  if (shape.shape === "leaf") return quote`return gqlLeaf(${value});`;
  const v = borrowed ? quote`${value}.clone()` : value;
  if (shape.shape === "one") return quote`return gqlOne(${v});`;
  if (shape.shape === "maybe") return quote`return gqlMaybe(${v});`;
  if (shape.shape === "many") return quote`return gqlMany(${v});`;
  return quote`return gqlManyMaybe(${v});`;
}

// @objectType: the class becomes a GraphQL object type named as it is. Its public instance fields
// and getters are fields, and its public methods fields whose parameters are arguments; an async
// method is awaited, and what a method throws is the field's error. Doc comments are descriptions.
export macro function objectType(input: AstStmt): AstStmt {
  let c = input;
  assert(c.kind === "class", "'@objectType' applies to a class, whose fields and methods are the type's");
  if (c.kind !== "class") return c;
  const className = c.name;
  assert(className !== null, "'@objectType' needs a named class");
  if (className === null) return c;
  let registers: AstStmt[] = [];
  let nested: AstStmt[] = [];
  let resolves: AstStmt[] = [];
  let seen: string[] = [];
  const reg = ident("gqlReg");
  const f = ident("gqlF");
  for (const m of c.members) {
    if (m.kind !== "field" && m.kind !== "method" && m.kind !== "get") continue;
    const name = gqlMemberName(m);
    if (name.length === 0) continue;
    if (name.startsWith("#") || name.startsWith("__")) continue;
    if (gqlModifier(m.modifiers, "static") || gqlModifier(m.modifiers, "private") || gqlModifier(m.modifiers, "protected")) continue;
    const where = className + "." + name;
    let written: AstType | null = null;
    let nullable = false;
    if (m.kind === "field") {
      written = m.type.clone();
      nullable = m.optional;
    } else {
      const r = m.returnType.clone();
      if (r !== null) written = gqlUnwrapPromise(r);
    }
    assert(written !== null, "'" + where + "' needs a written type for '@objectType' to give it a GraphQL type");
    if (written === null) continue;
    const shape = gqlShapeOf(written, nullable, where, false);
    const desc = gqlString(gqlDoc(m.doc));
    registers.push(quote`${reg.clone()}.add(${gqlString(name)}, ${gqlString(shape.type)}, ${desc});`);
    if (shape.object.length > 0 && shape.object !== className && !gqlSeen(seen, shape.object)) {
      seen.push(gqlText(shape.object));
      nested.push(quote`${ident(shape.object)}.__gqlRegister(${reg.clone()});`);
    }
    const key = gqlString(name);
    if (m.kind !== "method") {
      const give = gqlGive(shape, quote`this.${ident(name)}`, true);
      resolves.push(quote`if (${f.clone()}.name === ${key}) { ${give} }`);
      continue;
    }
    let args: AstExpr[] = [];
    for (const p of m.params) {
      assert(p.pattern.kind === "ident" && !p.rest, "'" + where + "' takes a parameter GraphQL can't name: arguments are plain named parameters");
      if (p.pattern.kind !== "ident") continue;
      const pname = gqlText(p.pattern.name);
      const pt = p.type.clone();
      assert(pt !== null, "'" + where + "' needs a written type on '" + pname + "' for GraphQL to give it");
      if (pt === null) continue;
      const pshape = gqlShapeOf(pt, p.optional, where + "(" + pname + ")", true);
      const d = p.default.clone();
      const text = d === null ? "" : gqlDefaultText(d, where + "(" + pname + ")");
      registers.push(quote`${reg.clone()}.arg(${gqlString(pname)}, ${gqlString(pshape.type)}, ${gqlString(text)});`);
      const written2: AstType = p.optional ? { kind: "union", types: [pt.clone(), { kind: "ref", name: "null", args: [], start: 0, end: 0 }], start: 0, end: 0 } : pt.clone();
      args.push(quote`JSON.parse<${written2}>(JSON.stringify(${f.clone()}.arg(${gqlString(pname)})))`);
    }
    const call: AstExpr = { kind: "call", callee: quote`this.${ident(name)}`, typeArgs: [], args, optional: false, start: 0, end: 0 };
    const r = m.returnType.clone();
    const awaited = gqlModifier(m.modifiers, "async") || (r !== null && r.kind === "ref" && r.name === "Promise");
    const value = ident("gqlV");
    const got = awaited ? quote`const ${value.clone()} = await ${call};` : quote`const ${value.clone()} = ${call};`;
    const give = gqlGive(shape, value.clone(), false);
    resolves.push(quote`if (${f.clone()}.name === ${key}) {
      try {
        ${got}
        ${give}
      } catch (e) {
        return gqlFail(e.message);
      }
    }`);
  }
  const typeName = gqlString(className);
  const self = ident(className);
  const desc = gqlString(gqlDoc(c.doc));
  let body: AstStmt[] = [quote`if (${reg.clone()}.has(${typeName.clone()})) return;`, quote`${reg.clone()}.object(${typeName.clone()}, ${desc});`];
  for (const s of registers) body.push(s.clone());
  for (const s of nested) body.push(s.clone());
  let resolveBody: AstStmt[] = [];
  for (const s of resolves) resolveBody.push(s.clone());
  resolveBody.push(quote`return gqlFail("no field " + ${f.clone()}.name);`);
  const k = quote`class X {
    static __gqlRegister(${reg.clone()}: Mut<GqlTypes>) {}
    __gqlTypes(this: Ref<this>, ${reg.clone()}: Mut<GqlTypes>): string {
      ${self.clone()}.__gqlRegister(${reg.clone()});
      return ${typeName.clone()};
    }
    async __gqlResolve(this: Ref<this>, ${f.clone()}: Ref<GqlField>): Promise<GqlOut> {}
  }`;
  let members: AstClassMember[] = [];
  for (const m of c.members) members.push(m.clone());
  if (k.kind === "class") {
    for (const member of k.members) {
      let made = member.clone();
      if (made.kind === "method" && typeof made.name === "string" && made.name === "__gqlRegister") made.body = body.clone();
      if (made.kind === "method" && typeof made.name === "string" && made.name === "__gqlResolve") made.body = resolveBody.clone();
      members.push(made);
    }
  }
  c.members = members;
  return c;
}

// A GraphQL literal for a default's JSON, as SDL writes it.
function gqlPrintJson(v: Ref<Json>): string {
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const x of v) parts.push(gqlPrintJson(x));
    return "[" + parts.join(", ") + "]";
  }
  return JSON.stringify(v);
}

function gqlDescription(d: string, indent: string): string {
  if (d.length === 0) return "";
  if (!d.includes("\n") && !d.includes("\"")) return indent + "\"" + d + "\"\n";
  return indent + "\"\"\"\n" + indent + d.replaceAll("\"\"\"", "\\\"\"\"").split("\n").join("\n" + indent) + "\n" + indent + "\"\"\"\n";
}

class GqlState {
  query: Dyn<GqlObject>;
  // The mutation root, when there is one.
  mutation: Dyn<GqlObject>[];
  types: GqlTypes;
  queryType: string;
  mutationType: string;
  constructor(query: Dyn<GqlObject>, mutation: Dyn<GqlObject>[], types: GqlTypes, queryType: string, mutationType: string) {
    this.query = query;
    this.mutation = mutation;
    this.types = types;
    this.queryType = queryType;
    this.mutationType = mutationType;
  }
}

// The answer to a request: its HTTP status and the response. document marks errors in the
// document or its variables, which application/json still answers with 200.
class GqlAnswer {
  status: i64 = 200;
  body: Json = null;
  document: boolean = false;
}

function gqlDocumentErrors(source: string, errors: Ref<GqlError[]>): GqlAnswer {
  let a = new GqlAnswer();
  a.status = 400;
  a.document = true;
  a.body = gqlResponse(gqlErrorsJson(source, errors), null, false);
  return a;
}

// A GraphQL schema: the query root's type and every type it reaches, and the mutation root's.
// One schema serves many requests at once; resolvers read the roots, so shared state they change
// is held in a Lock or an Atomic, as anywhere else.
export class Schema {
  #state: shared<GqlState>;

  constructor(query: Dyn<GqlObject>, mutation?: Dyn<GqlObject>) {
    let types = new GqlTypes();
    const queryType = query.__gqlTypes(types);
    let mutationType = "";
    let roots: Dyn<GqlObject>[] = [];
    if (mutation !== undefined) {
      mutationType = mutation.__gqlTypes(types);
      roots.push(mutation);
    }
    this.#state = shared(new GqlState(query, roots, types, queryType, mutationType));
  }

  // The schema in GraphQL's schema definition language.
  sdl(this: Ref<this>): string {
    const st = this.#state.clone();
    let out: string[] = [];
    if (st.queryType !== "Query" || (st.mutationType.length > 0 && st.mutationType !== "Mutation")) {
      let roots = "schema {\n  query: " + st.queryType + "\n";
      if (st.mutationType.length > 0) roots += "  mutation: " + st.mutationType + "\n";
      out.push(roots + "}");
    }
    // Copied out of the shared state: a loop straight over st.types.types would walk a
    // temporary.
    const types = st.types.clone();
    for (const t of types.types) {
      if (t.kind !== "OBJECT") continue;
      let text = gqlDescription(t.description, "") + "type " + t.name + " {\n";
      for (const f of t.fields) {
        text += gqlDescription(f.description, "  ") + "  " + f.name;
        if (f.args.length > 0) {
          let args: string[] = [];
          for (const a of f.args) args.push(a.name + ": " + a.type + (a.hasDefault ? " = " + gqlPrintJson(a.value) : ""));
          text += "(" + args.join(", ") + ")";
        }
        text += ": " + f.type + "\n";
      }
      out.push(text + "}");
    }
    return out.join("\n\n") + "\n";
  }

  // Runs a request: its document, its variables as a JSON object or null, and the operation to
  // run when the document has several. The response is { errors?, data? } as the spec gives it.
  async execute(this: Ref<this>, source: string, variables: Json = null, operationName: string = ""): Promise<Json> {
    const answer = await gqlAnswer(this.#state.clone(), source, variables, operationName, false);
    return answer.body;
  }

  // A handler for serve or a Router route serving GraphQL over HTTP: a POST of
  // { query, variables, operationName } as JSON, or a GET of them as query parameters, which
  // runs only queries.
  handler(this: Ref<this>): ServeHandler {
    const state = this.#state.clone();
    return async (req: Request) => {
      const res = await gqlHttp(state.clone(), req);
      return res;
    };
  }
}

function gqlRequestError(message: string, status: i64): GqlAnswer {
  let a = new GqlAnswer();
  a.status = status;
  let e = new Map<string, Json>();
  e.set("message", message);
  const errors: Json[] = [e];
  a.body = gqlResponse(errors, null, false);
  return a;
}

function gqlErrorsJson(source: string, errors: Ref<GqlError[]>): Json[] {
  let out: Json[] = [];
  for (const e of errors) {
    let m = new Map<string, Json>();
    m.set("message", e.message.clone());
    if (e.start >= 0) {
      const at: Json[] = [gqlLocation(source, e.start)];
      m.set("locations", at);
    }
    out.push(m);
  }
  return out;
}

async function gqlAnswer(state: shared<GqlState>, source: string, variables: Json, operationName: string, getOnly: boolean): Promise<GqlAnswer> {
  let doc = new GqlDocument();
  try {
    doc = parseGraphql(source);
  } catch (e) {
    const errors: GqlError[] = [e];
    return gqlDocumentErrors(source, errors);
  }
  const problems = validateGraphql(doc, state.types, state.queryType, state.mutationType);
  if (problems.length > 0) return gqlDocumentErrors(source, problems);
  let chosen: i64 = -1;
  for (let i: usize = 0; i < doc.operations.length; i++) {
    if (operationName.length === 0 ? doc.operations.length === 1 : doc.operations[i].name === operationName) chosen = i as i64;
  }
  if (chosen < 0) return gqlRequestError(operationName.length === 0 ? "Must provide operation name if query contains multiple operations." : "Unknown operation named \"" + operationName + "\".", 400);
  const op = doc.operations[chosen as usize].clone();
  if (getOnly && op.kind !== "query") return gqlRequestError("Can only perform a " + op.kind + " operation from a POST request.", 405);
  let problems2: GqlError[] = [];
  const vars = gqlCoerceVariables(op, variables, problems2);
  if (problems2.length > 0) return gqlDocumentErrors(source, problems2);
  let a = new GqlAnswer();
  if (op.kind === "mutation") {
    a.body = await gqlExecute(state.mutation[0], state.mutationType, op, doc, state.types.clone(), vars);
  } else {
    a.body = await gqlExecute(state.query, state.queryType, op, doc, state.types.clone(), vars);
  }
  return a;
}

// GraphQL over HTTP: application/json answers 200 whenever the request was well formed, and
// application/graphql-response+json, when the client accepts it, answers 400 for a document that
// fails to parse or validate or variables that don't fit it.
async function gqlHttp(state: shared<GqlState>, req: Request): Promise<Response> {
  const accept = req.headers.get("accept") ?? "";
  const modern = accept.includes("application/graphql-response+json");
  let source = "";
  let variables: Json = null;
  let operationName = "";
  if (req.method === "GET") {
    let params = new URLSearchParams("");
    try {
      params = new URL(req.url).searchParams;
    } catch (e) {
      params = new URLSearchParams("");
    }
    source = params.get("query") ?? "";
    operationName = params.get("operationName") ?? "";
    const vars = params.get("variables");
    if (vars !== null) {
      try {
        variables = JSON.parse(vars);
      } catch (e) {
        return gqlHttpAnswer(gqlRequestError("Variables are invalid JSON.", 400), modern);
      }
    }
  } else if (req.method === "POST") {
    const kind = req.headers.get("content-type") ?? "";
    if (!kind.startsWith("application/json") && !kind.startsWith("application/graphql-response+json")) return gqlHttpAnswer(gqlRequestError("A POST's body is JSON, with content-type application/json.", 415), modern);
    const text = await req.text();
    let body: Json = null;
    try {
      body = JSON.parse(text);
    } catch (e) {
      return gqlHttpAnswer(gqlRequestError("POST body sent invalid JSON.", 400), modern);
    }
    if (!(body instanceof Map)) return gqlHttpAnswer(gqlRequestError("POST body must be a JSON object.", 400), modern);
    const q = body.get("query");
    if (typeof q === "string") source = q.clone();
    const v = body.get("variables");
    if (v !== undefined) {
      if (v !== null && !(v instanceof Map)) return gqlHttpAnswer(gqlRequestError("Variables must be a JSON object.", 400), modern);
      variables = v.clone();
    }
    const o = body.get("operationName");
    if (typeof o === "string") operationName = o.clone();
  } else {
    let res = gqlHttpAnswer(gqlRequestError("GraphQL only supports GET and POST requests.", 405), modern);
    res.headers.set("allow", "GET, POST");
    return res;
  }
  if (source.length === 0) return gqlHttpAnswer(gqlRequestError("Must provide query string.", 400), modern);
  const answer = await gqlAnswer(state, source, variables, operationName, req.method === "GET");
  let res = gqlHttpAnswer(answer, modern);
  if (answer.status === 405) res.headers.set("allow", "POST");
  return res;
}

function gqlHttpAnswer(answer: Ref<GqlAnswer>, modern: boolean): Response {
  let headers = new Headers();
  headers.set("content-type", modern ? "application/graphql-response+json; charset=utf-8" : "application/json; charset=utf-8");
  const status = !modern && answer.document ? 200 : answer.status;
  return new Response(JSON.stringify(answer.body), { status, headers });
}
