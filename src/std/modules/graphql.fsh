// GraphQL, imported as std:graphql: classes marked @objectType are the schema's object types,
// their fields and methods its fields, and a Schema runs requests against a query root and an
// optional mutation root, as the GraphQL spec (October 2021) has them run. A union of string
// literals is an enum, a union of @objectType classes a union, an @interfaceType interface an
// interface, and an @inputType class an input object.

import { declarationOf } from "std:comptime";

// GraphQL's ID scalar, a string on the wire.
export type ID = string;

export class GqlArgDef {
  name: string = "";
  type: string = "";
  hasDefault: boolean = false;
  value: Json = null;
  // An input field written 'name?: T', left out of its object when a request doesn't give it.
  optional: boolean = false;
  description: string = "";
}

// An argument or input field, its default given as JSON text, "" for none.
function gqlArgDef(name: string, type: string, value: string): GqlArgDef {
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
  return a;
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
  // An input object's fields.
  inputs: GqlArgDef[] = [];
  // An enum's values, or a union's member types.
  values: string[] = [];
  // The interfaces an object type implements.
  interfaces: string[] = [];
}

// The schema's types, the built-in scalars first, each object type added by its class.
export class GqlTypes {
  types: GqlTypeDef[] = [];
  // The query root's type, whose fields include __schema and __type.
  root: string = "";

  constructor() {
    for (const n of ["Int", "Float", "String", "Boolean", "ID"]) {
      let t = new GqlTypeDef();
      t.name = n;
      t.kind = "SCALAR";
      t.description = gqlScalarDescription(n);
      this.types.push(t);
    }
  }

  has(this: Ref<this>, name: string): boolean {
    return this.at(name) >= 0;
  }

  // The type's place in types, -1 for one the schema doesn't have.
  at(this: Ref<this>, name: string): i64 {
    for (let i: usize = 0; i < this.types.length; i++)
      if (this.types[i].name === name) return i as i64;
    return -1;
  }

  // "SCALAR", "OBJECT", "INTERFACE", "UNION", "ENUM" or "INPUT_OBJECT", or "" for a type the
  // schema doesn't have.
  kindOf(this: Ref<this>, name: string): string {
    const i = this.at(name);
    if (i < 0) return "";
    return this.types[i as usize].kind.clone();
  }

  field(this: Ref<this>, type: string, name: string): GqlFieldDef | null {
    if (type === this.root && (name === "__schema" || name === "__type"))
      return gqlMetaRootField(name);
    const i = this.at(type);
    if (i < 0) return null;
    for (const f of this.types[i as usize].fields)
      if (f.name === name) return f.clone();
    return null;
  }

  // The object types a value of the type may be: an object type itself, a union's members, or
  // the object types implementing an interface.
  possible(this: Ref<this>, name: string): string[] {
    let out: string[] = [];
    const i = this.at(name);
    if (i < 0) return out;
    const t: Ref<GqlTypeDef> = this.types[i as usize];
    if (t.kind === "OBJECT") out.push(t.name.clone());
    if (t.kind === "UNION") for (const m of t.values) out.push(m.clone());
    if (t.kind === "INTERFACE") {
      for (const o of this.types)
        if (o.kind === "OBJECT" && o.interfaces.includes(name))
          out.push(o.name.clone());
    }
    return out;
  }

  // Whether a value of one type may be a value of the other, as a fragment spread needs.
  overlap(this: Ref<this>, a: string, b: string): boolean {
    const xs = this.possible(a);
    for (const x of this.possible(b)) if (xs.includes(x)) return true;
    return false;
  }

  // Starts a type of the kind, which the fields, arguments, input fields and interfaces added
  // next belong to.
  begin(this: Mut<this>, name: string, kind: string, description: string) {
    let t = new GqlTypeDef();
    t.name = name;
    t.kind = kind;
    t.description = description;
    this.types.push(t);
  }

  // An enum with its values, or a union with its member types, given as names apart by spaces,
  // unless the schema has it.
  listed(
    this: Mut<this>,
    name: string,
    kind: string,
    description: string,
    values: string,
  ) {
    if (this.has(name)) return;
    this.begin(name, kind, description);
    this.types[this.types.length - 1].values = values.split(" ");
  }

  // An interface the type begun last implements.
  implement(this: Mut<this>, name: string) {
    this.types[this.types.length - 1].interfaces.push(name);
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
    const last = this.types.length - 1;
    const field = this.types[last].fields.length - 1;
    this.types[last].fields[field].args.push(gqlArgDef(name, type, value));
  }

  // A field of the input object begun last; its default given as JSON text, "" for none.
  input(
    this: Mut<this>,
    name: string,
    type: string,
    value: string,
    optional: boolean,
  ) {
    let a = gqlArgDef(name, type, value);
    a.optional = optional;
    this.types[this.types.length - 1].inputs.push(a);
  }
}

// What @objectType gives a class: its type registered into a schema's types, a field resolved
// for a request, and a subscription field's events handed to a subscription as they come.
export interface GqlObject {
  __gqlTypes(this: Ref<this>, reg: Mut<GqlTypes>): string;
  __gqlTypename(this: Ref<this>): string;
  __gqlResolve(this: Ref<this>, f: Ref<GqlField>): Promise<GqlOut>;
  __gqlSubscribe(
    this: Ref<this>,
    f: Ref<GqlField>,
    events: Mut<GqlEvents>,
  ): Promise<void>;
}

// What @objectType and @inputType give a class: its type, and every type it reaches, registered
// into a schema's types. Schema.addType takes a class by it.
export interface GqlRegistered {
  static __gqlRegister(reg: Mut<GqlTypes>): void;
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

export function gqlPush<T extends GqlObject>(o: Mut<GqlOut>, v: T) {
  o.objs.push(v);
}

// The objects another resolver gave, added to a list's.
export function gqlAppend(o: Mut<GqlOut>, v: GqlOut) {
  let xs = v.objs;
  xs.reverse();
  while (xs.length > 0) o.objs.push(xs.pop()!);
}

export function gqlFail(message: string): GqlOut {
  let o = new GqlOut();
  o.failed = true;
  o.error = message;
  return o;
}

// A member's GraphQL type and how its value reaches the executor: "leaf", or "one", "maybe",
// "many" or "manyMaybe" of the composite type named by object. kind is the named type's kind, and
// values an enum's values or a union's member classes.
class GqlShape {
  type: string = "";
  shape: string = "leaf";
  object: string = "";
  kind: string = "SCALAR";
  values: string[] = [];
  description: string = "";
}

function gqlScalarOf(name: string): string {
  if (
    name === "i8" ||
    name === "i16" ||
    name === "i32" ||
    name === "i64" ||
    name === "u8" ||
    name === "u16" ||
    name === "u32" ||
    name === "u64" ||
    name === "isize" ||
    name === "usize"
  )
    return "Int";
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

const GQL_TYPES_HINT =
  ": fields are sized integers, number, string, boolean, ID, enums of string literals, @objectType classes, unions of them, Dyns of @interfaceType interfaces, arrays of these, or one of these or null";

function gqlDecorated(ds: Ref<AstExpr[]>, name: string): boolean {
  for (const d of ds) if (d.kind === "ident" && d.name === name) return true;
  return false;
}

function gqlHasMember(ms: Ref<AstClassMember[]>, name: string): boolean {
  for (const m of ms) if (gqlMemberName(m) === name) return true;
  return false;
}

// What std:graphql made of a declaration, before its macro has run or after: "OBJECT" for an
// @objectType class, "INPUT_OBJECT" for an @inputType one, "INTERFACE" for an @interfaceType
// interface, or "".
function gqlMarked(d: Ref<AstStmt>): string {
  if (d.kind === "class") {
    if (
      gqlDecorated(d.decorators, "objectType") ||
      gqlHasMember(d.members, "__gqlResolve")
    )
      return "OBJECT";
    if (
      gqlDecorated(d.decorators, "inputType") ||
      gqlHasMember(d.members, "__gqlRegister")
    )
      return "INPUT_OBJECT";
    return "";
  }
  if (d.kind === "interface") {
    const ds = d.decorators.clone();
    if (ds !== undefined && gqlDecorated(ds, "interfaceType"))
      return "INTERFACE";
    for (const m of d.members)
      if (
        m.kind === "method" &&
        typeof m.name === "string" &&
        m.name === "__gqlObject"
      )
        return "INTERFACE";
  }
  return "";
}

function gqlDeclDoc(d: Ref<AstStmt>): string {
  if (d.kind === "class") return gqlDoc(d.doc);
  if (d.kind === "typeAlias") return gqlDoc(d.doc);
  if (d.kind === "interface") return gqlDoc(d.doc);
  return "";
}

// A GraphQL name, which an enum value is written as.
function gqlIsName(s: string): boolean {
  if (s.length === 0 || s === "true" || s === "false" || s === "null")
    return false;
  let first = true;
  for (const c of s) {
    const letter =
      (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c === "_";
    if (!letter && (first || c < "0" || c > "9")) return false;
    first = false;
  }
  return true;
}

// An enum's values: the strings of a union of string literals, none for any other type.
function gqlEnumValues(t: Ref<AstType>, name: string): string[] {
  let out: string[] = [];
  let parts: AstType[] = [];
  if (t.kind === "union") for (const u of t.types) parts.push(u.clone());
  else parts.push(t.clone());
  for (const u of parts) {
    if (u.kind !== "literal" || u.value.kind !== "string") return [];
    const v = gqlText(u.value.value);
    assert(
      gqlIsName(v),
      "'" +
        name +
        "' is an enum whose value \"" +
        v +
        "\" GraphQL can't name: an enum value is a letter or '_', then letters, digits or '_', and not true, false or null",
    );
    out.push(v);
  }
  return out;
}

// A union's member classes, each an @objectType class this file can name; none when the type
// isn't a union of names.
function gqlUnionMembers(t: Ref<AstType>, name: string): string[] {
  let out: string[] = [];
  if (t.kind !== "union") return out;
  for (const u of t.types) {
    if (u.kind !== "ref" || u.args.length > 0) return [];
    const member = gqlText(u.name);
    const d = declarationOf(member);
    assert(
      d !== null,
      "'" +
        member +
        "', a member of the union '" +
        name +
        "', isn't declared or imported in this file; import it here for GraphQL to reach it",
    );
    if (d === null) return [];
    assert(
      gqlMarked(d) === "OBJECT",
      "'" +
        member +
        "', a member of the union '" +
        name +
        "', isn't an @objectType class, which a GraphQL union's members are",
    );
    out.push(member);
  }
  return out;
}

// The GraphQL type of a member's Fish type; input says it is an argument's or an input field's.
function gqlShapeOf(
  t: Ref<AstType>,
  nullable: boolean,
  where: string,
  input: boolean,
): GqlShape {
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
    assert(
      others === 1 && nulls > 0 && inner !== null,
      "'" +
        where +
        "' has a type GraphQL can't carry yet" +
        GQL_TYPES_HINT +
        "; name a union of classes with a type alias",
    );
    if (inner !== null) return gqlShapeOf(inner, true, where, input);
  }
  let element: AstType | null = null;
  if (t.kind === "array") element = t.element.clone();
  if (t.kind === "ref" && t.name === "Array" && t.args.length === 1)
    element = t.args[0].clone();
  if (element !== null) {
    let s = gqlShapeOf(element, false, where, input);
    s.type = "[" + s.type + "]" + bang;
    if (s.shape === "leaf") return s;
    assert(
      s.shape === "one",
      "'" +
        where +
        "' is a list of lists or of nullable objects, which GraphQL fields here can't give yet",
    );
    assert(
      !nullable || s.kind !== "INTERFACE",
      "'" +
        where +
        "' is a nullable list of an interface's values, which GraphQL fields here can't give yet",
    );
    s.shape = nullable ? "manyMaybe" : "many";
    return s;
  }
  let s = new GqlShape();
  if (t.kind === "ref" && t.name === "Dyn" && t.args.length === 1) {
    const held = t.args[0].clone();
    const name = held.kind === "ref" ? gqlText(held.name) : "";
    const d = name.length > 0 ? declarationOf(name) : null;
    assert(
      d !== null && gqlMarked(d) === "INTERFACE",
      "'" +
        where +
        "' holds a Dyn of something other than an @interfaceType interface, which GraphQL can't carry",
    );
    assert(
      !input,
      "'" +
        where +
        "' is an interface, which a GraphQL argument can't be: arguments are scalars, enums, @inputType classes, lists of these, or one of these or null",
    );
    if (d !== null) s.description = gqlDeclDoc(d);
    s.type = name + bang;
    s.shape = nullable ? "maybe" : "one";
    s.object = name;
    s.kind = "INTERFACE";
    return s;
  }
  assert(
    t.kind === "ref" && t.args.length === 0,
    "'" + where + "' has a type GraphQL can't carry yet" + GQL_TYPES_HINT,
  );
  if (t.kind !== "ref") return s;
  const scalar = gqlScalarOf(t.name);
  if (scalar.length > 0) {
    s.type = scalar + bang;
    return s;
  }
  const name = gqlText(t.name);
  s.type = name + bang;
  s.object = name;
  const d = declarationOf(name);
  assert(
    d !== null,
    "'" +
      where +
      "' names '" +
      name +
      "', which this file neither declares nor imports",
  );
  if (d === null) return s;
  s.description = gqlDeclDoc(d);
  if (d.kind === "typeAlias") {
    const values = gqlEnumValues(d.type, name);
    if (values.length > 0) {
      s.kind = "ENUM";
      s.values = values;
      return s;
    }
    const members = gqlUnionMembers(d.type, name);
    assert(
      members.length > 0,
      "'" +
        where +
        "' names '" +
        name +
        "', a type alias GraphQL can't carry: an enum is a union of string literals, and a union one of @objectType classes",
    );
    assert(
      !input,
      "'" +
        where +
        "' is the union '" +
        name +
        "', which a GraphQL argument can't be: arguments are scalars, enums, @inputType classes, lists of these, or one of these or null",
    );
    s.kind = "UNION";
    s.values = members;
    s.shape = nullable ? "maybe" : "one";
    return s;
  }
  const marked = gqlMarked(d);
  assert(
    marked !== "INTERFACE",
    "'" +
      where +
      "' holds the interface '" +
      name +
      "' itself; a value of an @interfaceType interface is held as a 'Dyn<" +
      name +
      ">'",
  );
  assert(
    marked === "OBJECT" || marked === "INPUT_OBJECT",
    "'" +
      where +
      "' names '" +
      name +
      "', which isn't an @objectType or @inputType class, an enum of string literals or a union of @objectType classes",
  );
  s.kind = marked;
  if (input) {
    assert(
      marked === "INPUT_OBJECT",
      "'" +
        where +
        "' is the object type '" +
        name +
        "', which a GraphQL argument can't be: arguments are scalars, enums, @inputType classes, lists of these, or one of these or null",
    );
    return s;
  }
  assert(
    marked === "OBJECT",
    "'" +
      where +
      "' gives the @inputType class '" +
      name +
      "', which GraphQL takes only as an argument",
  );
  s.shape = nullable ? "maybe" : "one";
  return s;
}

function gqlUnwrapPromise(t: Ref<AstType>): AstType {
  if (t.kind === "ref" && t.name === "Promise" && t.args.length === 1)
    return t.args[0].clone();
  return t.clone();
}

// The events' type of a method giving an AsyncGenerator, a subscription field; null for any other.
function gqlEventsOf(t: Ref<AstType>): AstType | null {
  if (t.kind === "ref" && t.name === "AsyncGenerator" && t.args.length >= 1)
    return t.args[0].clone();
  return null;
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
    if (inner.kind === "int" || inner.kind === "float")
      return "-" + gqlDefaultText(inner, where);
  }
  if (e.kind === "array" && e.elements.length === 0) return "[]";
  assert(
    false,
    "'" +
      where +
      "' has a default GraphQL can't show: a default is a literal number, string, boolean, null or []",
  );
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
  let out = '"';
  for (const c of s) {
    if (c === '"' || c === "\\") out += "\\" + c;
    else if (c === "\n") out += "\\n";
    else if (c === "\r") out += "\\r";
    else if (c === "\t") out += "\\t";
    else out += c;
  }
  return out + '"';
}

function gqlString(s: string): AstExpr {
  return { kind: "string", value: s, start: 0, end: 0 };
}

function gqlBool(b: boolean): AstExpr {
  return { kind: "bool", value: b, start: 0, end: 0 };
}

// Names apart by spaces, as comptime code can't call join.
function gqlJoined(xs: Ref<string[]>): string {
  let out = "";
  for (const x of xs) out += (out.length > 0 ? " " : "") + x;
  return out;
}

function gqlBlock(body: AstStmt[]): AstStmt {
  return { kind: "block", body, start: 0, end: 0 };
}

function gqlDoc(doc: Ref<string | undefined>): string {
  if (doc === undefined) return "";
  return doc.trim();
}

// The statement handing a value to the executor, as its shape takes it. A field is read through
// this, so a value in it is cloned or borrowed; a method's result is its own.
function gqlGive(
  shape: Ref<GqlShape>,
  value: AstExpr,
  borrowed: boolean,
): AstStmt {
  if (shape.shape === "leaf") return quote`return gqlLeaf(${value});`;
  if (shape.kind === "INTERFACE") return gqlGiveDyn(shape, value, borrowed);
  const v = borrowed ? quote`${value}.clone()` : value;
  if (shape.kind === "UNION") return gqlGiveUnion(shape, v);
  if (shape.shape === "one") return quote`return gqlOne(${v});`;
  if (shape.shape === "maybe") return quote`return gqlMaybe(${v});`;
  if (shape.shape === "many") return quote`return gqlMany(${v});`;
  return quote`return gqlManyMaybe(${v});`;
}

// A union's value given as the member class it holds, found by instanceof.
function gqlGiveUnion(shape: Ref<GqlShape>, value: AstExpr): AstStmt {
  const u = ident("gqlU");
  const o = ident("gqlO");
  const list = shape.shape === "many" || shape.shape === "manyMaybe";
  let body: AstStmt[] = [];
  if (!list) {
    body.push(quote`const ${u.clone()} = ${value};`);
    for (const m of shape.values)
      body.push(
        quote`if (${u.clone()} instanceof ${ident(m)}) return gqlOne(${u.clone()});`,
      );
    body.push(quote`return new GqlOut();`);
    return gqlBlock(body);
  }
  const l = ident("gqlL");
  body.push(quote`const ${l.clone()} = ${value};`);
  if (shape.shape === "manyMaybe")
    body.push(quote`if (${l.clone()} === null) return new GqlOut();`);
  body.push(quote`let ${o.clone()} = new GqlOut();`);
  body.push(quote`${o.clone()}.list = true;`);
  let each: AstStmt[] = [];
  for (const m of shape.values)
    each.push(
      quote`if (${u.clone()} instanceof ${ident(m)}) gqlPush(${o.clone()}, ${u.clone()}.clone());`,
    );
  const loop = quote`for (const ${u.clone()} of ${l.clone()}) {}`;
  if (loop.kind === "forOf") {
    let made = loop.clone();
    made.body = each;
    body.push(made);
  }
  body.push(quote`return ${o.clone()};`);
  return gqlBlock(body);
}

// An interface's value, held as a Dyn, given as the object it is through __gqlObject.
function gqlGiveDyn(
  shape: Ref<GqlShape>,
  value: AstExpr,
  borrowed: boolean,
): AstStmt {
  if (shape.shape === "one") return quote`return ${value}.__gqlObject();`;
  const u = ident("gqlU");
  const o = ident("gqlO");
  if (shape.shape === "maybe") {
    const v = borrowed ? quote`${value}.clone()` : value;
    let body: AstStmt[] = [
      quote`const ${u.clone()} = ${v};`,
      quote`if (${u.clone()} === null) return new GqlOut();`,
    ];
    body.push(quote`return ${u.clone()}.__gqlObject();`);
    return gqlBlock(body);
  }
  let body: AstStmt[] = [
    quote`let ${o.clone()} = new GqlOut();`,
    quote`${o.clone()}.list = true;`,
  ];
  body.push(
    quote`for (const ${u.clone()} of ${value}) gqlAppend(${o.clone()}, ${u.clone()}.__gqlObject());`,
  );
  body.push(quote`return ${o.clone()};`);
  return gqlBlock(body);
}

// The statements registering the type a shape names, unless it is the class registering itself
// or one already registered from here. An object or input class registers itself; an enum, a
// union and an interface are registered where they are used, as they hold no code.
function gqlRegistration(
  shape: Ref<GqlShape>,
  self: string,
  seen: Mut<string[]>,
): AstStmt[] {
  let out: AstStmt[] = [];
  if (
    shape.object.length === 0 ||
    shape.object === self ||
    gqlSeen(seen, shape.object)
  )
    return out;
  seen.push(gqlText(shape.object));
  const reg = ident("gqlReg");
  const name = gqlString(shape.object);
  const desc = gqlString(shape.description);
  if (shape.kind === "OBJECT" || shape.kind === "INPUT_OBJECT")
    out.push(quote`${ident(shape.object)}.__gqlRegister(${reg.clone()});`);
  else if (shape.kind === "ENUM")
    out.push(
      quote`${reg.clone()}.listed(${name}, "ENUM", ${desc}, ${gqlString(gqlJoined(shape.values))});`,
    );
  else if (shape.kind === "UNION") {
    out.push(
      quote`${reg.clone()}.listed(${name}, "UNION", ${desc}, ${gqlString(gqlJoined(shape.values))});`,
    );
    for (const m of shape.values) {
      if (m === self || gqlSeen(seen, m)) continue;
      seen.push(gqlText(m));
      out.push(quote`${ident(m)}.__gqlRegister(${reg.clone()});`);
    }
  } else if (shape.kind === "INTERFACE") {
    for (const s of gqlInterfaceRegistration(shape.object, seen))
      out.push(s.clone());
  }
  return out;
}

// A method's parameters registered as the arguments of the field added last, and the JSON.parse
// of each from the field a request asks for; field reads the request's field.
function gqlParams(
  params: Ref<AstParam[]>,
  where: string,
  defaults: boolean,
  registers: Mut<AstStmt[]>,
  nested: Mut<AstStmt[]>,
  args: Mut<AstExpr[]>,
  self: string,
  seen: Mut<string[]>,
) {
  const reg = ident("gqlReg");
  const f = ident("gqlF");
  for (const p of params) {
    assert(
      p.pattern.kind === "ident" && !p.rest,
      "'" +
        where +
        "' takes a parameter GraphQL can't name: arguments are plain named parameters",
    );
    if (p.pattern.kind !== "ident") continue;
    const pname = gqlText(p.pattern.name);
    const pt = p.type.clone();
    assert(
      pt !== null,
      "'" +
        where +
        "' needs a written type on '" +
        pname +
        "' for GraphQL to give it",
    );
    if (pt === null) continue;
    const pshape = gqlShapeOf(pt, p.optional, where + "(" + pname + ")", true);
    const d = p.default.clone();
    const text =
      d === null || !defaults
        ? ""
        : gqlDefaultText(d, where + "(" + pname + ")");
    registers.push(
      quote`${reg.clone()}.arg(${gqlString(pname)}, ${gqlString(pshape.type)}, ${gqlString(text)});`,
    );
    for (const s of gqlRegistration(pshape, self, seen)) nested.push(s.clone());
    const written: AstType = p.optional
      ? {
          kind: "union",
          types: [
            pt.clone(),
            { kind: "ref", name: "null", args: [], start: 0, end: 0 },
          ],
          start: 0,
          end: 0,
        }
      : pt.clone();
    args.push(
      quote`JSON.parse<${written}>(JSON.stringify(${f.clone()}.arg(${gqlString(pname)})))`,
    );
  }
}

// The statements registering an @interfaceType interface: its fields, as an object type's are,
// then the types they reach. Written where the interface is used, as an interface holds no code.
function gqlInterfaceRegistration(
  name: string,
  seen: Mut<string[]>,
): AstStmt[] {
  let out: AstStmt[] = [];
  const d = declarationOf(name);
  if (d === null || d.kind !== "interface") return out;
  const reg = ident("gqlReg");
  let body: AstStmt[] = [
    quote`${reg.clone()}.begin(${gqlString(name)}, "INTERFACE", ${gqlString(gqlDoc(d.doc))});`,
  ];
  let nested: AstStmt[] = [];
  for (const m of d.members) {
    if (m.kind !== "property" && m.kind !== "method") continue;
    let field = "";
    if (m.kind === "property" && typeof m.name === "string")
      field = gqlText(m.name);
    if (m.kind === "method" && typeof m.name === "string")
      field = gqlText(m.name);
    if (field.length === 0 || field.startsWith("__")) continue;
    const where = name + "." + field;
    let written: AstType | null = null;
    let nullable = false;
    let doc = "";
    if (m.kind === "property") {
      written = m.type.clone();
      nullable = m.optional;
      doc = gqlDoc(m.doc);
    }
    if (m.kind === "method") {
      const r = m.returns.clone();
      if (r !== null) written = gqlUnwrapPromise(r);
      doc = gqlDoc(m.doc);
    }
    assert(
      written !== null,
      "'" +
        where +
        "' needs a written type for '@interfaceType' to give it a GraphQL type",
    );
    if (written === null) continue;
    const shape = gqlShapeOf(written, nullable, where, false);
    body.push(
      quote`${reg.clone()}.add(${gqlString(field)}, ${gqlString(shape.type)}, ${gqlString(doc)});`,
    );
    if (m.kind === "method") {
      let unused: AstExpr[] = [];
      gqlParams(m.params, where, false, body, nested, unused, name, seen);
    }
    for (const s of gqlRegistration(shape, name, seen)) nested.push(s.clone());
  }
  for (const s of nested) body.push(s.clone());
  out.push({
    kind: "if",
    cond: quote`!${reg.clone()}.has(${gqlString(name)})`,
    then: body,
    else: null,
    start: 0,
    end: 0,
  });
  return out;
}

// The interfaces a class implements that are @interfaceType interfaces.
function gqlInterfacesOf(c: Ref<AstStmt>): string[] {
  let out: string[] = [];
  if (c.kind !== "class") return out;
  for (const t of c.implements) {
    if (t.kind !== "ref" || t.args.length > 0) continue;
    const d = declarationOf(t.name);
    if (d !== null && gqlMarked(d) === "INTERFACE") out.push(gqlText(t.name));
  }
  return out;
}

// The members a macro adds to a class, from a quoted class holding them, each method's body given.
function gqlAdded(
  made: Ref<AstStmt>,
  bodies: Ref<Map<string, AstStmt[]>>,
): AstClassMember[] {
  let out: AstClassMember[] = [];
  if (made.kind !== "class") return out;
  for (const member of made.members) {
    let m = member.clone();
    const name = gqlMemberName(m);
    const body = bodies.get(name);
    if (m.kind === "method" && body !== undefined) m.body = body.clone();
    out.push(m);
  }
  return out;
}

// @objectType: the class becomes a GraphQL object type named as it is. Its public instance fields
// and getters are fields, and its public methods fields whose parameters are arguments; an async
// method is awaited, and what a method throws is the field's error. Doc comments are descriptions.
// The @interfaceType interfaces it implements are the interfaces the object type implements. A
// method giving an AsyncGenerator is a subscription field, each value it yields an event.
export macro function objectType(input: AstStmt): AstStmt {
  let c = input;
  assert(
    c.kind === "class",
    "'@objectType' applies to a class, whose fields and methods are the type's",
  );
  if (c.kind !== "class") return c;
  const className = c.name;
  assert(className !== null, "'@objectType' needs a named class");
  if (className === null) return c;
  const interfaces = gqlInterfacesOf(c);
  let registers: AstStmt[] = [];
  let nested: AstStmt[] = [];
  let resolves: AstStmt[] = [];
  let subscribes: AstStmt[] = [];
  let events: AstClassMember[] = [];
  let seen: string[] = [];
  const reg = ident("gqlReg");
  const f = ident("gqlF");
  const sink = ident("gqlS");
  for (const i of interfaces) {
    registers.push(quote`${reg.clone()}.implement(${gqlString(i)});`);
    let shape = new GqlShape();
    shape.object = gqlText(i);
    shape.kind = "INTERFACE";
    for (const s of gqlRegistration(shape, className, seen))
      nested.push(s.clone());
  }
  for (const m of c.members) {
    if (m.kind !== "field" && m.kind !== "method" && m.kind !== "get") continue;
    const name = gqlMemberName(m);
    if (name.length === 0) continue;
    if (name.startsWith("#") || name.startsWith("__")) continue;
    if (
      gqlModifier(m.modifiers, "static") ||
      gqlModifier(m.modifiers, "private") ||
      gqlModifier(m.modifiers, "protected")
    )
      continue;
    const where = className + "." + name;
    let written: AstType | null = null;
    let nullable = false;
    let stream = false;
    if (m.kind === "field") {
      written = m.type.clone();
      nullable = m.optional;
    } else {
      const r = m.returnType.clone();
      if (r !== null) {
        const each = gqlEventsOf(r);
        stream = each !== null;
        written = each !== null ? each : gqlUnwrapPromise(r);
      }
    }
    assert(
      written !== null,
      "'" +
        where +
        "' needs a written type for '@objectType' to give it a GraphQL type",
    );
    if (written === null) continue;
    const shape = gqlShapeOf(written, nullable, where, false);
    const desc = gqlString(gqlDoc(m.doc));
    registers.push(
      quote`${reg.clone()}.add(${gqlString(name)}, ${gqlString(shape.type)}, ${desc});`,
    );
    for (const s of gqlRegistration(shape, className, seen))
      nested.push(s.clone());
    const key = gqlString(name);
    if (m.kind !== "method") {
      const give = gqlGive(shape, quote`this.${ident(name)}`, true);
      resolves.push(quote`if (${f.clone()}.name === ${key}) { ${give} }`);
      continue;
    }
    let args: AstExpr[] = [];
    gqlParams(m.params, where, true, registers, nested, args, className, seen);
    const call: AstExpr = {
      kind: "call",
      callee: quote`this.${ident(name)}`,
      typeArgs: [],
      args,
      optional: false,
      start: 0,
      end: 0,
    };
    if (stream && m.kind === "method") {
      resolves.push(
        quote`if (${f.clone()}.name === ${key.clone()}) return gqlFail(${gqlString("'" + where + "' gives a stream of events, which only a subscription operation reads")});`,
      );
      const event = "__gqlEvent_" + name;
      const each = ident("gqlV");
      const loop = quote`for await (const ${each.clone()} of ${call}) await ${sink.clone()}.emit(this.${ident(event)}(${each.clone()}));`;
      // Arguments are parsed from JSON, which may throw, as may a generator declaring throws; a
      // try around nothing that throws is refused.
      if (m.params.length > 0 || m.throws !== undefined) {
        subscribes.push(quote`if (${f.clone()}.name === ${key.clone()}) {
          try {
            ${loop}
          } catch (e) {
            ${sink.clone()}.fail(e.message);
          }
          return;
        }`);
      } else
        subscribes.push(quote`if (${f.clone()}.name === ${key.clone()}) {
        ${loop}
        return;
      }`);
      if (written !== null) {
        const made = quote`class X {
          __gqlEvent(this: Ref<this>, ${each.clone()}: ${written.clone()}): GqlOut {}
        }`;
        let bodies = new Map<string, AstStmt[]>();
        bodies.set("__gqlEvent", [gqlGive(shape, each.clone(), false)]);
        for (const e of gqlAdded(made, bodies)) {
          let x = e.clone();
          if (x.kind === "method") x.name = event;
          events.push(x);
        }
      }
      continue;
    }
    const r = m.returnType.clone();
    const awaited =
      gqlModifier(m.modifiers, "async") ||
      (r !== null && r.kind === "ref" && r.name === "Promise");
    const value = ident("gqlV");
    const got = awaited
      ? quote`const ${value.clone()} = await ${call};`
      : quote`const ${value.clone()} = ${call};`;
    const give = gqlGive(shape, value.clone(), false);
    // As for subscriptions, only parsed arguments and a declared throws can throw.
    if (m.params.length > 0 || m.throws !== undefined) {
      resolves.push(quote`if (${f.clone()}.name === ${key}) {
        try {
          ${got}
          ${give}
        } catch (e) {
          return gqlFail(e.message);
        }
      }`);
    } else
      resolves.push(quote`if (${f.clone()}.name === ${key}) {
      ${got}
      ${give}
    }`);
  }
  const typeName = gqlString(className);
  const self = ident(className);
  const desc = gqlString(gqlDoc(c.doc));
  let body: AstStmt[] = [
    quote`if (${reg.clone()}.has(${typeName.clone()})) return;`,
    quote`${reg.clone()}.begin(${typeName.clone()}, "OBJECT", ${desc});`,
  ];
  for (const s of registers) body.push(s.clone());
  for (const s of nested) body.push(s.clone());
  let resolveBody: AstStmt[] = [];
  for (const s of resolves) resolveBody.push(s.clone());
  resolveBody.push(quote`return gqlFail("no field " + ${f.clone()}.name);`);
  let subscribeBody: AstStmt[] = [];
  for (const s of subscribes) subscribeBody.push(s.clone());
  subscribeBody.push(
    quote`${sink.clone()}.fail("no subscription field " + ${f.clone()}.name);`,
  );
  let bodies = new Map<string, AstStmt[]>();
  bodies.set("__gqlRegister", body);
  bodies.set("__gqlResolve", resolveBody);
  bodies.set("__gqlSubscribe", subscribeBody);
  const k = quote`class X {
    static __gqlRegister(${reg.clone()}: Mut<GqlTypes>) {}
    __gqlTypes(this: Ref<this>, ${reg.clone()}: Mut<GqlTypes>): string {
      ${self.clone()}.__gqlRegister(${reg.clone()});
      return ${typeName.clone()};
    }
    __gqlTypename(this: Ref<this>): string {
      return ${typeName.clone()};
    }
    async __gqlResolve(this: Ref<this>, ${f.clone()}: Ref<GqlField>): Promise<GqlOut> {}
    async __gqlSubscribe(this: Ref<this>, ${f.clone()}: Ref<GqlField>, ${sink.clone()}: Mut<GqlEvents>): Promise<void> {}
  }`;
  let members: AstClassMember[] = [];
  for (const m of c.members) members.push(m.clone());
  for (const m of gqlAdded(k, bodies)) members.push(m.clone());
  for (const m of events) members.push(m.clone());
  // An interface's values are held as Dyns of it, which give the object they hold through this.
  if (interfaces.length > 0) {
    const own = quote`class X {
      __gqlObject(this: Ref<this>): GqlOut {
        return gqlOne(this.clone());
      }
    }`;
    for (const m of gqlAdded(own, new Map<string, AstStmt[]>()))
      members.push(m.clone());
  }
  c.members = members;
  return c;
}

// @inputType: the class becomes a GraphQL input object type named as it is, which arguments take.
// Its public instance fields and its constructor's public parameters are the type's fields: a
// literal initializer or default is the field's default, and an optional field is left out when
// a request doesn't give it. It is read from JSON, as '@derive(Json)' has it read.
export macro function inputType(input: AstStmt): AstStmt {
  let c = input;
  assert(
    c.kind === "class",
    "'@inputType' applies to a class, whose fields are the input type's",
  );
  if (c.kind !== "class") return c;
  const className = c.name;
  assert(className !== null, "'@inputType' needs a named class");
  if (className === null) return c;
  let registers: AstStmt[] = [];
  let nested: AstStmt[] = [];
  let seen: string[] = [];
  const reg = ident("gqlReg");
  for (const m of c.members) {
    if (m.kind === "constructor") {
      for (const p of m.params) {
        if (
          p.modifiers.length === 0 ||
          gqlModifier(p.modifiers, "private") ||
          gqlModifier(p.modifiers, "protected")
        )
          continue;
        if (p.pattern.kind !== "ident") continue;
        const t = p.type.clone();
        const name = gqlText(p.pattern.name);
        const where = className + "." + name;
        assert(
          t !== null,
          "'" +
            where +
            "' needs a written type for '@inputType' to give it a GraphQL type",
        );
        if (t === null) continue;
        const d = p.default.clone();
        gqlInputField(
          t,
          p.optional,
          d === null ? "" : gqlDefaultText(d, where),
          name,
          where,
          registers,
          nested,
          className,
          seen,
        );
      }
      continue;
    }
    if (m.kind !== "field") continue;
    const name = gqlMemberName(m);
    if (name.length === 0 || name.startsWith("#") || name.startsWith("__"))
      continue;
    if (
      gqlModifier(m.modifiers, "static") ||
      gqlModifier(m.modifiers, "private") ||
      gqlModifier(m.modifiers, "protected")
    )
      continue;
    const where = className + "." + name;
    const t = m.type.clone();
    assert(
      t !== null,
      "'" +
        where +
        "' needs a written type for '@inputType' to give it a GraphQL type",
    );
    if (t === null) continue;
    const init = m.init.clone();
    gqlInputField(
      t,
      m.optional,
      init === null ? "" : gqlDefaultText(init, where),
      name,
      where,
      registers,
      nested,
      className,
      seen,
    );
  }
  const typeName = gqlString(className);
  let body: AstStmt[] = [
    quote`if (${reg.clone()}.has(${typeName.clone()})) return;`,
    quote`${reg.clone()}.begin(${typeName.clone()}, "INPUT_OBJECT", ${gqlString(gqlDoc(c.doc))});`,
  ];
  for (const s of registers) body.push(s.clone());
  for (const s of nested) body.push(s.clone());
  let bodies = new Map<string, AstStmt[]>();
  bodies.set("__gqlRegister", body);
  const k = quote`class X {
    static __gqlRegister(${reg.clone()}: Mut<GqlTypes>) {}
  }`;
  let members: AstClassMember[] = [];
  for (const m of c.members) members.push(m.clone());
  for (const m of gqlAdded(k, bodies)) members.push(m.clone());
  c.members = members;
  let derives: string[] = [];
  const before = c.derives.clone();
  if (before !== undefined) for (const x of before) derives.push(gqlText(x));
  if (!gqlSeen(derives, "Json")) derives.push("Json");
  c.derives = derives;
  return c;
}

function gqlInputField(
  t: AstType,
  optional: boolean,
  text: string,
  name: string,
  where: string,
  registers: Mut<AstStmt[]>,
  nested: Mut<AstStmt[]>,
  self: string,
  seen: Mut<string[]>,
) {
  const shape = gqlShapeOf(t, optional, where, true);
  registers.push(
    quote`${ident("gqlReg")}.input(${gqlString(name)}, ${gqlString(shape.type)}, ${gqlString(text)}, ${gqlBool(optional)});`,
  );
  for (const s of gqlRegistration(shape, self, seen)) nested.push(s.clone());
}

// @interfaceType: the interface becomes a GraphQL interface named as it is. Its properties and
// methods are its fields, a value of it is held as a 'Dyn' of it, and the @objectType classes
// implementing it are the object types it may be.
export macro function interfaceType(input: AstStmt): AstStmt {
  let d = input;
  assert(
    d.kind === "interface",
    "'@interfaceType' applies to an interface, whose members are the GraphQL interface's fields",
  );
  if (d.kind !== "interface") return d;
  const k = quote`interface X {
    __gqlObject(this: Ref<this>): GqlOut;
  }`;
  let members: AstTypeMember[] = [];
  for (const m of d.members) members.push(m.clone());
  if (k.kind === "interface")
    for (const m of k.members) members.push(m.clone());
  d.members = members;
  return d;
}

// A GraphQL literal for a default's JSON, as SDL writes it.
// An enum's values are names, written bare.
function gqlPrintJson(v: Ref<Json>, bare: boolean): string {
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const x of v) parts.push(gqlPrintJson(x, bare));
    return "[" + parts.join(", ") + "]";
  }
  if (bare && typeof v === "string") return v.clone();
  return JSON.stringify(v);
}

// An argument or input field as SDL writes it, with its default.
function gqlInputText(a: Ref<GqlArgDef>, types: Ref<GqlTypes>): string {
  return (
    a.name +
    ": " +
    a.type +
    (a.hasDefault
      ? " = " + gqlPrintJson(a.value, types.kindOf(gqlNamed(a.type)) === "ENUM")
      : "")
  );
}

function gqlDescription(d: string, indent: string): string {
  if (d.length === 0) return "";
  if (!d.includes("\n") && !d.includes('"')) return indent + '"' + d + '"\n';
  return (
    indent +
    '"""\n' +
    indent +
    d
      .replaceAll('"""', '\\"""')
      .split("\n")
      .join("\n" + indent) +
    "\n" +
    indent +
    '"""\n'
  );
}

// Default query limits: high enough for standard GraphQL introspection while refusing abusive
// depth or cost before running any resolver.
export const GQL_DEFAULT_MAX_DEPTH: i64 = 15;
export const GQL_DEFAULT_MAX_COMPLEXITY: i64 = 100000;
export const GQL_DEFAULT_LIST_SIZE: i64 = 10;
const GQL_COST_CAP: i64 = 9007199254740991;

class GqlState {
  query: shared<GqlHeld>;
  // The mutation root, when there is one.
  mutation: shared<GqlHeld>[];
  // The subscription root, when there is one.
  subscription: shared<GqlHeld>[] = [];
  types: GqlTypes;
  queryType: string;
  mutationType: string;
  subscriptionType: string = "";
  maxFields: i64 = 250000;
  maxDepth: i64 = GQL_DEFAULT_MAX_DEPTH;
  maxComplexity: i64 = GQL_DEFAULT_MAX_COMPLEXITY;
  defaultListSize: i64 = GQL_DEFAULT_LIST_SIZE;
  fieldCosts: Map<string, i64> = new Map<string, i64>();
  constructor(
    query: shared<GqlHeld>,
    mutation: shared<GqlHeld>[],
    types: GqlTypes,
    queryType: string,
    mutationType: string,
  ) {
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

// maxFields is how much one response may take, 250,000 unless given. One is counted for each field
// of each object, each item of a list, each value given to a field's argument beyond those the
// request writes once, each key in an error's path, and each fragment or skipped selection as it is
// walked, and one more for each 64 characters of a response key or of a string argument. A request
// that takes more gets an error and no data. Raise it for a response as large as 10,000 rows of 25
// fields, or a list of 250,000 numbers.
// Service-level limits for a GraphQL schema. maxFields caps response size at execution time;
// maxDepth and maxComplexity (or maxCost) reject overly deep or expensive operations after
// parsing and before any resolver runs, counting aliases, expanded fragments and list sizes.
export type SchemaOptions = {
  maxFields?: i64;
  maxDepth?: i64;
  maxComplexity?: i64;
  maxCost?: i64;
  defaultListSize?: i64;
  fieldCosts?: Map<string, i64>;
};

// A GraphQL schema: the query root's type and every type it reaches, and the mutation and
// subscription roots'. One schema serves many requests at once; resolvers read the roots, so
// shared state they change is held in a Lock or an Atomic, as anywhere else. A subscription root's
// fields are methods giving an AsyncGenerator, served over WebSocket by ws().
export class Schema {
  #state: shared<GqlState>;

  constructor(
    query: Dyn<GqlObject>,
    mutation?: Dyn<GqlObject>,
    subscription?: Dyn<GqlObject>,
    options: SchemaOptions = {},
  ) {
    let types = new GqlTypes();
    const queryType = query.__gqlTypes(types);
    let mutationType = "";
    let roots: shared<GqlHeld>[] = [];
    if (mutation !== undefined) {
      mutationType = mutation.__gqlTypes(types);
      roots.push(shared(new GqlHeld(mutation)));
    }
    let subscriptionType = "";
    let streams: shared<GqlHeld>[] = [];
    if (subscription !== undefined) {
      subscriptionType = subscription.__gqlTypes(types);
      streams.push(shared(new GqlHeld(subscription)));
    }
    types.root = queryType.clone();
    gqlIntrospectionTypes(types);
    let st = new GqlState(
      shared(new GqlHeld(query)),
      roots,
      types,
      queryType,
      mutationType,
    );
    st.subscription = streams;
    st.subscriptionType = subscriptionType;
    // Clamped, as what the request itself holds is added to it.
    const most = options.maxFields ?? st.maxFields;
    st.maxFields = Math.max(0, Math.min(most, GQL_COST_CAP));
    const depth = options.maxDepth ?? st.maxDepth;
    st.maxDepth = Math.max(0, Math.min(depth, GQL_COST_CAP));
    const complexity = options.maxComplexity ?? options.maxCost ?? st.maxComplexity;
    st.maxComplexity = Math.max(0, Math.min(complexity, GQL_COST_CAP));
    const listSize = options.defaultListSize ?? st.defaultListSize;
    st.defaultListSize = Math.max(1, Math.min(listSize, GQL_COST_CAP));
    if (options.fieldCosts !== undefined)
      st.fieldCosts = options.fieldCosts.clone();
    this.#state = shared(st);
  }

  // Adds an object type the roots don't reach, as graphql-js's 'types' option does: a class that
  // only an interface field gives, so a request may spread a fragment on it and get it back.
  addType<T extends GqlRegistered>(this: Mut<this>) {
    const st = this.#state.clone();
    let types = st.types.clone();
    T.__gqlRegister(types);
    let roots: shared<GqlHeld>[] = [];
    for (const m of st.mutation) roots.push(m.clone());
    let streams: shared<GqlHeld>[] = [];
    for (const s of st.subscription) streams.push(s.clone());
    let next = new GqlState(
      st.query.clone(),
      roots,
      types,
      st.queryType.clone(),
      st.mutationType.clone(),
    );
    next.subscription = streams;
    next.subscriptionType = st.subscriptionType.clone();
    next.maxFields = st.maxFields;
    next.maxDepth = st.maxDepth;
    next.maxComplexity = st.maxComplexity;
    next.defaultListSize = st.defaultListSize;
    next.fieldCosts = st.fieldCosts.clone();
    this.#state = shared(next);
  }

  // The schema in GraphQL's schema definition language.
  sdl(this: Ref<this>): string {
    const st = this.#state.clone();
    let out: string[] = [];
    if (
      st.queryType !== "Query" ||
      (st.mutationType.length > 0 && st.mutationType !== "Mutation") ||
      (st.subscriptionType.length > 0 && st.subscriptionType !== "Subscription")
    ) {
      let roots = "schema {\n  query: " + st.queryType + "\n";
      if (st.mutationType.length > 0)
        roots += "  mutation: " + st.mutationType + "\n";
      if (st.subscriptionType.length > 0)
        roots += "  subscription: " + st.subscriptionType + "\n";
      out.push(roots + "}");
    }
    // Copied out of the shared state: a loop straight over st.types.types would walk a
    // temporary.
    const types = st.types.clone();
    for (const t of types.types) {
      if (t.kind === "SCALAR" || t.name.startsWith("__")) continue;
      let text = gqlDescription(t.description, "");
      if (t.kind === "UNION") {
        out.push(text + "union " + t.name + " = " + t.values.join(" | "));
        continue;
      }
      if (t.kind === "ENUM") {
        text += "enum " + t.name + " {\n";
        for (const v of t.values) text += "  " + v + "\n";
        out.push(text + "}");
        continue;
      }
      if (t.kind === "INPUT_OBJECT") {
        text += "input " + t.name + " {\n";
        for (const a of t.inputs) text += "  " + gqlInputText(a, types) + "\n";
        out.push(text + "}");
        continue;
      }
      text += (t.kind === "INTERFACE" ? "interface " : "type ") + t.name;
      if (t.interfaces.length > 0)
        text += " implements " + t.interfaces.join(" & ");
      text += " {\n";
      for (const f of t.fields) {
        text += gqlDescription(f.description, "  ") + "  " + f.name;
        if (f.args.length > 0) {
          let args: string[] = [];
          for (const a of f.args) args.push(gqlInputText(a, types));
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
  async execute(
    this: Ref<this>,
    source: string,
    variables: Json = null,
    operationName: string = "",
  ): Promise<Json> {
    const answer = await gqlAnswer(
      this.#state.clone(),
      source,
      variables,
      operationName,
      false,
    );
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

  // A handler for Router.ws serving the schema over the graphql-ws protocol, as the graphql-ws
  // package names it graphql-transport-ws: subscriptions, and queries and mutations too. The
  // route lists the protocol for the handshake to accept it:
  // 'app.ws("/graphql", schema.ws(), { protocols: ["graphql-transport-ws"] })'.
  ws(this: Ref<this>): (ws: ServerWebSocket, req: Request) => Promise<void> {
    const state = this.#state.clone();
    return async (ws: ServerWebSocket, req: Request) => {
      await gqlWsSession(state.clone(), ws, req);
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
  const lines = gqlLines(source);
  for (const e of errors) {
    let m = new Map<string, Json>();
    m.set("message", e.message.clone());
    if (e.start >= 0) {
      const at: Json[] = [gqlLocation(lines, e.start)];
      m.set("locations", at);
    }
    out.push(m);
  }
  return out;
}

function gqlSaturatingAdd(a: i64, b: i64): i64 {
  if (a >= GQL_COST_CAP || b >= GQL_COST_CAP) return GQL_COST_CAP;
  if (a > GQL_COST_CAP - b) return GQL_COST_CAP;
  return a + b;
}

function gqlSaturatingMul(a: i64, b: i64): i64 {
  if (a <= 0 || b <= 0) return 0;
  if (a >= GQL_COST_CAP || b >= GQL_COST_CAP) return GQL_COST_CAP;
  if (a > GQL_COST_CAP / b) return GQL_COST_CAP;
  return a * b;
}

function gqlClampListArg(n: f64, fallback: i64): i64 {
  if (Number.isNaN(n) || n <= 0) return fallback;
  if (n >= (GQL_COST_CAP as f64)) return GQL_COST_CAP;
  const v = Math.trunc(n) as i64;
  return v < 1 ? fallback : v;
}

function gqlIsListArgName(name: string): boolean {
  return (
    name === "first" ||
    name === "last" ||
    name === "limit" ||
    name === "take"
  );
}

function gqlFieldCost(
  parentType: string,
  fieldName: string,
  fieldCosts: Ref<Map<string, i64>>,
): i64 {
  const qualified = fieldCosts.get(parentType + "." + fieldName);
  if (qualified !== undefined) return qualified < 0 ? 0 : Math.min(qualified, GQL_COST_CAP);
  const bare = fieldCosts.get(fieldName);
  if (bare !== undefined) return bare < 0 ? 0 : Math.min(bare, GQL_COST_CAP);
  return 1;
}

function gqlListMultiplier(
  s: Ref<GqlSelection>,
  def: Ref<GqlFieldDef | null>,
  isList: boolean,
  vars: Ref<Map<string, Json>>,
  defaultListSize: i64,
): i64 {
  const fallback = isList ? Math.max(1, defaultListSize) : 1;
  let found = false;
  let best: i64 = 1;
  for (const a of s.args) {
    if (!gqlIsListArgName(a.name)) continue;
    if (a.value.kind === "int") {
      const candidate = gqlClampListArg(
        parseFloat(a.value.text) ?? 0,
        fallback,
      );
      if (!found || candidate > best) best = candidate;
      found = true;
    } else if (a.value.kind === "variable") {
      const got = vars.get(a.value.text);
      if (got !== undefined && typeof got === "number") {
        const candidate = gqlClampListArg(got, fallback);
        if (!found || candidate > best) best = candidate;
        found = true;
      }
    }
  }
  if (found) return Math.max(1, best);
  if (def !== null) {
    for (const d of def.args) {
      if (!gqlIsListArgName(d.name)) continue;
      if (d.hasDefault && typeof d.value === "number") {
        const candidate = gqlClampListArg(d.value, fallback);
        if (!found || candidate > best) best = candidate;
        found = true;
      }
    }
  }
  return found ? Math.max(1, best) : fallback;
}

class GqlLimitScore {
  depth: i64 = 0;
  cost: i64 = 0;
  depthStart: i64 = -1;
}

class GqlLimitEval {
  defaultListSize: i64;
  // 0 = unvisited, 1 = visiting (active stack), 2 = memoized.
  fragState: i64[] = [];
  fragScore: GqlLimitScore[] = [];
  errors: GqlError[] = [];

  constructor(fragCount: usize, defaultListSize: i64) {
    this.defaultListSize = defaultListSize;
    for (let i: usize = 0; i < fragCount; i++) {
      this.fragState.push(0);
      this.fragScore.push(new GqlLimitScore());
    }
  }

  evalSet(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    vars: Ref<Map<string, Json>>,
    fieldCosts: Ref<Map<string, i64>>,
    setIndex: i64,
    parentType: string,
  ): GqlLimitScore {
    let score = new GqlLimitScore();
    if (setIndex < 0 || (setIndex as usize) >= doc.sets.length) return score;
    const items: Ref<GqlSelection[]> = doc.sets[setIndex as usize];
    for (const s of items) {
      if (!gqlIncluded(s.directives, vars, types)) continue;
      if (s.kind === "field") {
        const baseCost = gqlFieldCost(parentType, s.name, fieldCosts);
        if (s.set < 0) {
          score.cost = gqlSaturatingAdd(score.cost, baseCost);
          if (1 > score.depth) {
            score.depth = 1;
            score.depthStart = s.start;
          }
          continue;
        }
        const def = types.field(parentType, s.name);
        const childType = def !== null ? gqlNamed(def.type) : "";
        const isList = def !== null && gqlIsList(gqlNullable(def.type));
        const mult = gqlListMultiplier(
          s,
          def,
          isList,
          vars,
          this.defaultListSize,
        );
        const child = this.evalSet(
          doc,
          types,
          vars,
          fieldCosts,
          s.set,
          childType,
        );
        const fieldDepth = gqlSaturatingAdd(1, child.depth);
        const fieldCost = gqlSaturatingAdd(
          baseCost,
          gqlSaturatingMul(mult, child.cost),
        );
        score.cost = gqlSaturatingAdd(score.cost, fieldCost);
        if (fieldDepth > score.depth) {
          score.depth = fieldDepth;
          score.depthStart = child.depthStart >= 0 ? child.depthStart : s.start;
        }
      } else if (s.kind === "inline") {
        const condType = s.on.length > 0 ? s.on.clone() : parentType.clone();
        const sub = this.evalSet(doc, types, vars, fieldCosts, s.set, condType);
        score.cost = gqlSaturatingAdd(score.cost, sub.cost);
        if (sub.depth > score.depth) {
          score.depth = sub.depth;
          score.depthStart = sub.depthStart >= 0 ? sub.depthStart : s.start;
        }
      } else {
        const places = doc.named.get(s.name);
        if (places === undefined || places.length === 0) continue;
        const fi = places[0] as usize;
        if (fi >= this.fragState.length) continue;
        if (this.fragState[fi] === 1) {
          this.errors.push(
            new GqlError(
              'Cannot spread fragment "' + s.name + '" within itself.',
              s.start,
            ),
          );
          continue;
        }
        if (this.fragState[fi] === 0) {
          this.fragState[fi] = 1;
          const frag: Ref<GqlFragment> = doc.fragments[fi];
          const computed = this.evalSet(
            doc,
            types,
            vars,
            fieldCosts,
            frag.set,
            frag.on.clone(),
          );
          this.fragScore[fi] = computed;
          this.fragState[fi] = 2;
        }
        const sub: Ref<GqlLimitScore> = this.fragScore[fi];
        score.cost = gqlSaturatingAdd(score.cost, sub.cost);
        if (sub.depth > score.depth) {
          score.depth = sub.depth;
          score.depthStart = sub.depthStart >= 0 ? sub.depthStart : s.start;
        }
      }
    }
    return score;
  }
}

// Checks an operation's expanded depth and complexity against the schema's limits, before any
// resolver runs. Aliases and expanded fragments are counted in full, list arguments scale child
// complexity with saturating arithmetic, and cyclic fragments are rejected cleanly.
export function checkGraphqlLimits(
  doc: Ref<GqlDocument>,
  op: Ref<GqlOperation>,
  rootType: string,
  types: Ref<GqlTypes>,
  vars: Ref<Map<string, Json>>,
  maxDepth: i64,
  maxComplexity: i64,
  defaultListSize: i64,
  fieldCosts: Ref<Map<string, i64>>,
): GqlError[] {
  let evaler = new GqlLimitEval(doc.fragments.length, defaultListSize);
  const score = evaler.evalSet(doc, types, vars, fieldCosts, op.set, rootType);
  if (evaler.errors.length > 0) return evaler.errors;
  let out: GqlError[] = [];
  if (score.depth > maxDepth) {
    out.push(
      new GqlError(
        "Query depth " +
          String(score.depth) +
          " exceeds maximum allowed depth of " +
          String(maxDepth) +
          ".",
        score.depthStart >= 0 ? score.depthStart : op.start,
      ),
    );
  }
  if (score.cost > maxComplexity) {
    out.push(
      new GqlError(
        "Query complexity " +
          String(score.cost) +
          " exceeds maximum allowed complexity of " +
          String(maxComplexity) +
          ".",
        op.start,
      ),
    );
  }
  return out;
}

async function gqlAnswer(
  state: shared<GqlState>,
  source: string,
  variables: Json,
  operationName: string,
  getOnly: boolean,
): Promise<GqlAnswer> {
  let doc = new GqlDocument();
  try {
    doc = parseGraphql(source);
  } catch (e) {
    const errors: GqlError[] = [e];
    return gqlDocumentErrors(source, errors);
  }
  const problems = validateGraphql(
    doc,
    state.types,
    state.queryType,
    state.mutationType,
    state.subscriptionType,
  );
  if (problems.length > 0) return gqlDocumentErrors(source, problems);
  let chosen: i64 = -1;
  for (let i: usize = 0; i < doc.operations.length; i++) {
    if (
      operationName.length === 0
        ? doc.operations.length === 1
        : doc.operations[i].name === operationName
    )
      chosen = i as i64;
  }
  if (chosen < 0)
    return gqlRequestError(
      operationName.length === 0
        ? "Must provide operation name if query contains multiple operations."
        : 'Unknown operation named "' + operationName + '".',
      400,
    );
  const op = doc.operations[chosen as usize].clone();
  if (getOnly && op.kind !== "query")
    return gqlRequestError(
      "Can only perform a " + op.kind + " operation from a POST request.",
      405,
    );
  if (op.kind === "subscription") {
    let refused = gqlRequestError(
      "Subscriptions are not supported over HTTP; serve them over WebSocket with Schema.ws().",
      400,
    );
    refused.document = true;
    return refused;
  }
  let problems2: GqlError[] = [];
  const vars = gqlCoerceVariables(op, variables, problems2, state.types);
  if (problems2.length > 0) return gqlDocumentErrors(source, problems2);
  let a = new GqlAnswer();
  const mutating = op.kind === "mutation";
  const root = mutating ? state.mutation[0].clone() : state.query.clone();
  const rootType = mutating
    ? state.mutationType.clone()
    : state.queryType.clone();
  const limitProblems = checkGraphqlLimits(
    doc,
    op,
    rootType.clone(),
    state.types,
    vars,
    state.maxDepth,
    state.maxComplexity,
    state.defaultListSize,
    state.fieldCosts,
  );
  if (limitProblems.length > 0)
    return gqlDocumentErrors(source, limitProblems);
  a.body = await gqlLoading(
    state.clone(),
    root,
    rootType,
    op,
    doc,
    state.types.clone(),
    vars,
    null,
  );
  return a;
}

// GraphQL over HTTP: application/json answers 200 whenever the request was well formed, and
// application/graphql-response+json, when the client accepts it, answers 400 for a document that
// fails to parse or validate or variables that don't fit it.
async function gqlHttp(
  state: shared<GqlState>,
  req: Request,
): Promise<Response> {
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
        return gqlHttpAnswer(
          gqlRequestError("Variables are invalid JSON.", 400),
          modern,
        );
      }
    }
  } else if (req.method === "POST") {
    const kind = req.headers.get("content-type") ?? "";
    if (
      !kind.startsWith("application/json") &&
      !kind.startsWith("application/graphql-response+json")
    )
      return gqlHttpAnswer(
        gqlRequestError(
          "A POST's body is JSON, with content-type application/json.",
          415,
        ),
        modern,
      );
    const text = await req.text();
    let body: Json = null;
    try {
      body = JSON.parse(text);
    } catch (e) {
      return gqlHttpAnswer(
        gqlRequestError("POST body sent invalid JSON.", 400),
        modern,
      );
    }
    if (!(body instanceof Map))
      return gqlHttpAnswer(
        gqlRequestError("POST body must be a JSON object.", 400),
        modern,
      );
    const q = body.get("query");
    if (typeof q === "string") source = q.clone();
    const v = body.get("variables");
    if (v !== undefined) {
      if (v !== null && !(v instanceof Map))
        return gqlHttpAnswer(
          gqlRequestError("Variables must be a JSON object.", 400),
          modern,
        );
      variables = v.clone();
    }
    const o = body.get("operationName");
    if (typeof o === "string") operationName = o.clone();
  } else {
    let res = gqlHttpAnswer(
      gqlRequestError("GraphQL only supports GET and POST requests.", 405),
      modern,
    );
    res.headers.set("allow", "GET, POST");
    return res;
  }
  if (source.length === 0)
    return gqlHttpAnswer(
      gqlRequestError("Must provide query string.", 400),
      modern,
    );
  const answer = await gqlAnswer(
    state,
    source,
    variables,
    operationName,
    req.method === "GET",
  );
  let res = gqlHttpAnswer(answer, modern);
  if (answer.status === 405) res.headers.set("allow", "POST");
  return res;
}

function gqlHttpAnswer(answer: Ref<GqlAnswer>, modern: boolean): Response {
  let headers = new Headers();
  headers.set(
    "content-type",
    modern
      ? "application/graphql-response+json; charset=utf-8"
      : "application/json; charset=utf-8",
  );
  const status = !modern && answer.document ? 200 : answer.status;
  return new Response(JSON.stringify(answer.body), { status, headers });
}
