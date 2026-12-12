// Introspection, as the GraphQL spec (October 2021) and graphql-js answer it: __schema and
// __type on the query root, and the __Schema, __Type, __Field, __InputValue, __EnumValue and
// __Directive types read from the schema's own types. Nothing in a Fish schema is deprecated yet,
// so every isDeprecated is false.

// graphql-js's descriptions of the built-in scalars.
function gqlScalarDescription(name: string): string {
  if (name === "Int")
    return "The `Int` scalar type represents non-fractional signed whole numeric values. Int can represent values between -(2^31) and 2^31 - 1.";
  if (name === "Float")
    return "The `Float` scalar type represents signed double-precision fractional values as specified by [IEEE 754](https://en.wikipedia.org/wiki/IEEE_floating_point).";
  if (name === "String")
    return "The `String` scalar type represents textual data, represented as UTF-8 character sequences. The String type is most often used by GraphQL to represent free-form human-readable text.";
  if (name === "Boolean")
    return "The `Boolean` scalar type represents `true` or `false`.";
  return 'The `ID` scalar type represents a unique identifier, often used to refetch an object or as key for a cache. The ID type appears in a JSON response as a String; when serialized, the ID type is a String. Should not be presented as a human-readable string. When expected as an input type, any string (such as `"4"`) or integer (such as `4`) input value will be accepted as an ID.';
}

// The query root's __schema and __type fields.
function gqlMetaRootField(name: string): GqlFieldDef {
  let f = new GqlFieldDef();
  f.name = name;
  if (name === "__schema") {
    f.type = "__Schema!";
    f.description = "Access the current type schema of this server.";
    return f;
  }
  f.type = "__Type";
  f.description = "Request the type information of a single type.";
  f.args.push(gqlArgDef("name", "String!", ""));
  return f;
}

// The introspection types, added after the schema's own.
function gqlIntrospectionTypes(reg: Mut<GqlTypes>) {
  reg.begin(
    "__Schema",
    "OBJECT",
    "A GraphQL Schema defines the capabilities of a GraphQL server. It exposes all available types and directives on the server, as well as the entry points for query, mutation, and subscription operations.",
  );
  reg.add("description", "String", "");
  reg.add(
    "types",
    "[__Type!]!",
    "A list of all types supported by this server.",
  );
  reg.add(
    "queryType",
    "__Type!",
    "The type that query operations will be rooted at.",
  );
  reg.add(
    "mutationType",
    "__Type",
    "If this server supports mutation, the type that mutation operations will be rooted at.",
  );
  reg.add(
    "subscriptionType",
    "__Type",
    "If this server support subscription, the type that subscription operations will be rooted at.",
  );
  reg.add(
    "directives",
    "[__Directive!]!",
    "A list of all directives supported by this server.",
  );
  reg.begin(
    "__Type",
    "OBJECT",
    "The fundamental unit of any GraphQL Schema is the type. There are many kinds of types in GraphQL as represented by the `__TypeKind` enum.\n\nDepending on the kind of a type, certain fields describe information about that type. Scalar types provide no information beyond a name, description and optional `specifiedByURL`, while Enum types provide their values. Object and Interface types provide the fields they describe. Abstract types, Union and Interface, provide the Object types possible at runtime. List and NonNull types compose other types.",
  );
  reg.add("kind", "__TypeKind!", "");
  reg.add("name", "String", "");
  reg.add("description", "String", "");
  reg.add("specifiedByURL", "String", "");
  reg.add("fields", "[__Field!]", "");
  reg.arg("includeDeprecated", "Boolean", "false");
  reg.add("interfaces", "[__Type!]", "");
  reg.add("possibleTypes", "[__Type!]", "");
  reg.add("enumValues", "[__EnumValue!]", "");
  reg.arg("includeDeprecated", "Boolean", "false");
  reg.add("inputFields", "[__InputValue!]", "");
  reg.arg("includeDeprecated", "Boolean", "false");
  reg.add("ofType", "__Type", "");
  reg.listed(
    "__TypeKind",
    "ENUM",
    "An enum describing what kind of type a given `__Type` is.",
    "SCALAR OBJECT INTERFACE UNION ENUM INPUT_OBJECT LIST NON_NULL",
  );
  reg.begin(
    "__Field",
    "OBJECT",
    "Object and Interface types are described by a list of Fields, each of which has a name, potentially a list of arguments, and a return type.",
  );
  reg.add("name", "String!", "");
  reg.add("description", "String", "");
  reg.add("args", "[__InputValue!]!", "");
  reg.arg("includeDeprecated", "Boolean", "false");
  reg.add("type", "__Type!", "");
  reg.add("isDeprecated", "Boolean!", "");
  reg.add("deprecationReason", "String", "");
  reg.begin(
    "__InputValue",
    "OBJECT",
    "Arguments provided to Fields or Directives and the input fields of an InputObject are represented as Input Values which describe their type and optionally a default value.",
  );
  reg.add("name", "String!", "");
  reg.add("description", "String", "");
  reg.add("type", "__Type!", "");
  reg.add(
    "defaultValue",
    "String",
    "A GraphQL-formatted string representing the default value for this input value.",
  );
  reg.add("isDeprecated", "Boolean!", "");
  reg.add("deprecationReason", "String", "");
  reg.begin(
    "__EnumValue",
    "OBJECT",
    "One possible value for a given Enum. Enum values are unique values, not a placeholder for a string or numeric value. However an Enum value is returned in a JSON response as a string.",
  );
  reg.add("name", "String!", "");
  reg.add("description", "String", "");
  reg.add("isDeprecated", "Boolean!", "");
  reg.add("deprecationReason", "String", "");
  reg.begin(
    "__Directive",
    "OBJECT",
    "A Directive provides a way to describe alternate runtime execution and type validation behavior in a GraphQL document.\n\nIn some cases, you need to provide options to alter GraphQL's execution behavior in ways field arguments will not suffice, such as conditionally including or skipping a field. Directives provide this by describing additional information to the executor.",
  );
  reg.add("name", "String!", "");
  reg.add("description", "String", "");
  reg.add("isRepeatable", "Boolean!", "");
  reg.add("locations", "[__DirectiveLocation!]!", "");
  reg.add("args", "[__InputValue!]!", "");
  reg.arg("includeDeprecated", "Boolean", "false");
  reg.listed(
    "__DirectiveLocation",
    "ENUM",
    "A Directive can be adjacent to many parts of the GraphQL language, a __DirectiveLocation describes one such possible adjacencies.",
    "QUERY MUTATION SUBSCRIPTION FIELD FRAGMENT_DEFINITION FRAGMENT_SPREAD INLINE_FRAGMENT VARIABLE_DEFINITION SCHEMA SCALAR OBJECT FIELD_DEFINITION ARGUMENT_DEFINITION INTERFACE UNION ENUM_VALUE ENUM INPUT_OBJECT INPUT_FIELD_DEFINITION",
  );
}

class GqlDirectiveDef {
  name: string = "";
  description: string = "";
  locations: string[] = [];
  args: GqlArgDef[] = [];
}

function gqlDirective(
  name: string,
  description: string,
  locations: string,
  arg: string,
  type: string,
  value: string,
  argDescription: string,
): GqlDirectiveDef {
  let d = new GqlDirectiveDef();
  d.name = name;
  d.description = description;
  d.locations = locations.split(" ");
  let a = gqlArgDef(arg, type, value);
  a.description = argDescription;
  d.args.push(a);
  return d;
}

// The directives a schema has, graphql-js's specified ones; only @include and @skip are run.
function gqlDirectives(): GqlDirectiveDef[] {
  return [
    gqlDirective(
      "include",
      "Directs the executor to include this field or fragment only when the `if` argument is true.",
      "FIELD FRAGMENT_SPREAD INLINE_FRAGMENT",
      "if",
      "Boolean!",
      "",
      "Included when true.",
    ),
    gqlDirective(
      "skip",
      "Directs the executor to skip this field or fragment when the `if` argument is true.",
      "FIELD FRAGMENT_SPREAD INLINE_FRAGMENT",
      "if",
      "Boolean!",
      "",
      "Skipped when true.",
    ),
    gqlDirective(
      "deprecated",
      "Marks an element of a GraphQL schema as no longer supported.",
      "FIELD_DEFINITION ARGUMENT_DEFINITION INPUT_FIELD_DEFINITION ENUM_VALUE",
      "reason",
      "String",
      '"No longer supported"',
      "Explains why this element was deprecated, usually also including a suggestion for how to access supported similar data. Formatted using the Markdown syntax, as specified by [CommonMark](https://commonmark.org/).",
    ),
    gqlDirective(
      "specifiedBy",
      "Exposes a URL that specifies the behavior of this scalar.",
      "SCALAR",
      "url",
      "String!",
      "",
      "The URL that specifies the behavior of this scalar.",
    ),
  ];
}

// Whether introspection lists a type: any the schema has but a built-in scalar nothing names, as
// graphql-js leaves those out of its types.
function gqlShown(types: Ref<GqlTypes>, name: string): boolean {
  const i = types.at(name);
  if (i < 0) return false;
  if (types.types[i as usize].kind !== "SCALAR") return true;
  for (const t of types.types) {
    for (const f of t.fields) {
      if (gqlNamed(f.type) === name) return true;
      for (const a of f.args) if (gqlNamed(a.type) === name) return true;
    }
    for (const a of t.inputs) if (gqlNamed(a.type) === name) return true;
  }
  return false;
}

// An introspection object of type meta. A __Type names its type by reference, as "[Int!]!"; a
// __Field, __EnumValue or __InputValue is found by its owner type, its place in the owner's fields
// or values, and an argument's place in the field's (at -1 for an input object's own fields); a
// __Directive by name, and its arguments by "@" and the name.
class GqlMeta {
  state: shared<GqlState>;
  meta: string;
  ref: string;
  at: i64;
  arg: i64;

  constructor(
    state: shared<GqlState>,
    meta: string,
    ref: string,
    at: i64,
    arg: i64,
  ) {
    this.state = state;
    this.meta = meta;
    this.ref = ref;
    this.at = at;
    this.arg = arg;
  }

  __gqlTypes(this: Ref<this>, _reg: Mut<GqlTypes>): string {
    return this.meta.clone();
  }

  __gqlTypename(this: Ref<this>): string {
    return this.meta.clone();
  }

  async __gqlResolve(this: Ref<this>, f: Ref<GqlField>): Promise<GqlOut> {
    return gqlMetaResolve(this, this.state.types, f.name);
  }

  async __gqlSubscribe(
    this: Ref<this>,
    f: Ref<GqlField>,
    events: Mut<GqlEvents>,
  ): Promise<void> {
    events.fail("no subscription field " + f.name);
  }
}

// What __schema or __type gives.
function gqlMetaRoot(
  state: shared<GqlState>,
  types: Ref<GqlTypes>,
  f: Ref<GqlField>,
): GqlOut {
  if (f.name === "__schema")
    return gqlOne(new GqlMeta(state, "__Schema", "", -1, -1));
  const name = f.arg("name");
  if (typeof name === "string" && gqlShown(types, name))
    return gqlOne(new GqlMeta(state, "__Type", name.clone(), -1, -1));
  return new GqlOut();
}

function gqlMetaJson(v: Json): GqlOut {
  let o = new GqlOut();
  o.leaf = v;
  return o;
}

// A description, null when there is none.
function gqlMetaText(s: string): GqlOut {
  if (s.length === 0) return new GqlOut();
  return gqlMetaJson(s.clone());
}

function gqlMetaOf(
  m: Ref<GqlMeta>,
  meta: string,
  ref: string,
  at: i64,
  arg: i64,
): GqlMeta {
  return new GqlMeta(m.state.clone(), meta, ref, at, arg);
}

function gqlMetaResolve(
  m: Ref<GqlMeta>,
  types: Ref<GqlTypes>,
  field: string,
): GqlOut {
  if (m.meta === "__Schema") return gqlMetaSchema(m, types, field);
  if (m.meta === "__Type") return gqlMetaType(m, types, field);
  if (field === "isDeprecated") return gqlMetaJson(false);
  if (field === "deprecationReason") return new GqlOut();
  if (m.meta === "__Directive") return gqlMetaDirective(m, field);
  if (m.meta === "__InputValue") return gqlMetaInput(m, types, field);
  const t: Ref<GqlTypeDef> = types.types[types.at(m.ref) as usize];
  if (m.meta === "__EnumValue") {
    if (field === "name") return gqlMetaJson(t.values[m.at as usize].clone());
    return new GqlOut();
  }
  const def: Ref<GqlFieldDef> = t.fields[m.at as usize];
  if (field === "name") return gqlMetaJson(def.name.clone());
  if (field === "description") return gqlMetaText(def.description);
  if (field === "type") return gqlOne(gqlMetaOf(m, "__Type", def.type, -1, -1));
  let args: GqlMeta[] = [];
  for (let i: usize = 0; i < def.args.length; i++)
    args.push(gqlMetaOf(m, "__InputValue", m.ref, m.at, i as i64));
  return gqlMany(args);
}

function gqlMetaSchema(
  m: Ref<GqlMeta>,
  types: Ref<GqlTypes>,
  field: string,
): GqlOut {
  if (field === "types") {
    let out: GqlMeta[] = [];
    for (const t of types.types)
      if (gqlShown(types, t.name))
        out.push(gqlMetaOf(m, "__Type", t.name, -1, -1));
    return gqlMany(out);
  }
  if (field === "queryType")
    return gqlOne(gqlMetaOf(m, "__Type", m.state.queryType, -1, -1));
  if (field === "mutationType" && m.state.mutationType.length > 0)
    return gqlOne(gqlMetaOf(m, "__Type", m.state.mutationType, -1, -1));
  if (field === "subscriptionType" && m.state.subscriptionType.length > 0)
    return gqlOne(gqlMetaOf(m, "__Type", m.state.subscriptionType, -1, -1));
  if (field === "directives") {
    let out: GqlMeta[] = [];
    for (const d of gqlDirectives())
      out.push(gqlMetaOf(m, "__Directive", d.name, -1, -1));
    return gqlMany(out);
  }
  return new GqlOut();
}

function gqlMetaType(
  m: Ref<GqlMeta>,
  types: Ref<GqlTypes>,
  field: string,
): GqlOut {
  if (gqlNonNull(m.ref) || gqlIsList(m.ref)) {
    const nonNull = gqlNonNull(m.ref);
    if (field === "kind") return gqlMetaJson(nonNull ? "NON_NULL" : "LIST");
    if (field === "ofType")
      return gqlOne(
        gqlMetaOf(
          m,
          "__Type",
          nonNull ? gqlNullable(m.ref) : gqlItem(m.ref),
          -1,
          -1,
        ),
      );
    return new GqlOut();
  }
  const i = types.at(m.ref);
  if (i < 0) return new GqlOut();
  const t: Ref<GqlTypeDef> = types.types[i as usize];
  if (field === "kind") return gqlMetaJson(t.kind.clone());
  if (field === "name") return gqlMetaJson(t.name.clone());
  if (field === "description") return gqlMetaText(t.description);
  const composite = t.kind === "OBJECT" || t.kind === "INTERFACE";
  let out: GqlMeta[] = [];
  if (field === "fields" && composite) {
    for (let k: usize = 0; k < t.fields.length; k++)
      out.push(gqlMetaOf(m, "__Field", t.name, k as i64, -1));
  } else if (field === "interfaces" && composite) {
    for (const n of t.interfaces) out.push(gqlMetaOf(m, "__Type", n, -1, -1));
  } else if (
    field === "possibleTypes" &&
    (t.kind === "INTERFACE" || t.kind === "UNION")
  ) {
    for (const n of types.possible(t.name))
      out.push(gqlMetaOf(m, "__Type", n, -1, -1));
  } else if (field === "enumValues" && t.kind === "ENUM") {
    for (let k: usize = 0; k < t.values.length; k++)
      out.push(gqlMetaOf(m, "__EnumValue", t.name, k as i64, -1));
  } else if (field === "inputFields" && t.kind === "INPUT_OBJECT") {
    for (let k: usize = 0; k < t.inputs.length; k++)
      out.push(gqlMetaOf(m, "__InputValue", t.name, -1, k as i64));
  } else {
    return new GqlOut();
  }
  return gqlMany(out);
}

function gqlMetaDirective(m: Ref<GqlMeta>, field: string): GqlOut {
  for (const d of gqlDirectives()) {
    if (d.name !== m.ref) continue;
    if (field === "name") return gqlMetaJson(d.name.clone());
    if (field === "description") return gqlMetaText(d.description);
    if (field === "isRepeatable") return gqlMetaJson(false);
    if (field === "locations") {
      let xs: Json[] = [];
      for (const l of d.locations) xs.push(l.clone());
      return gqlMetaJson(xs);
    }
    let out: GqlMeta[] = [];
    for (let k: usize = 0; k < d.args.length; k++)
      out.push(gqlMetaOf(m, "__InputValue", "@" + d.name, -1, k as i64));
    return gqlMany(out);
  }
  return new GqlOut();
}

// The argument or input field an __InputValue names.
function gqlMetaArg(m: Ref<GqlMeta>, types: Ref<GqlTypes>): GqlArgDef {
  if (m.ref.startsWith("@")) {
    for (const d of gqlDirectives())
      if ("@" + d.name === m.ref) return d.args[m.arg as usize].clone();
  }
  const t: Ref<GqlTypeDef> = types.types[types.at(m.ref) as usize];
  if (m.at < 0) return t.inputs[m.arg as usize].clone();
  return t.fields[m.at as usize].args[m.arg as usize].clone();
}

function gqlMetaInput(
  m: Ref<GqlMeta>,
  types: Ref<GqlTypes>,
  field: string,
): GqlOut {
  const a = gqlMetaArg(m, types);
  if (field === "name") return gqlMetaJson(a.name.clone());
  if (field === "description") return gqlMetaText(a.description);
  if (field === "type") return gqlOne(gqlMetaOf(m, "__Type", a.type, -1, -1));
  if (field === "defaultValue" && a.hasDefault)
    return gqlMetaJson(
      gqlPrintJson(a.value, types.kindOf(gqlNamed(a.type)) === "ENUM"),
    );
  return new GqlOut();
}
