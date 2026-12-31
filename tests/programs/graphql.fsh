// std:graphql: @objectType classes as a GraphQL schema, run by Schema.execute and served over HTTP.
// case: graphql_queries
// expect: "type Query {\n  \"Says hello.\"\n  hello(name: String! = \"world\"): String!\n  user(id: ID!): User!\n  numbers: [Int!]!\n}\n\ntype User {\n  id: ID!\n  name: String!\n  age: Int!\n  nick: String\n  best: User\n  friends(first: Int! = 2): [User!]!\n  boom: String!\n}\n\ntype Mutation {\n  bump(by: Int!): Int!\n}\n"
// expect: {"data":{"hello":"hello fish","greeting":"hello world"}}
// expect: {"data":{"user":{"id":"7","name":"fish","age":3,"nick":null,"__typename":"User","friends":[{"name":"friend 0","best":null}]}}}
// expect: {"errors":[{"message":"no user 0","locations":[{"line":1,"column":3}],"path":["user"]}],"data":null}
// expect: {"errors":[{"message":"Cannot query field \"nope\" on type \"User\".","locations":[{"line":1,"column":19}]}]}
// expect: {"errors":[{"message":"String cannot represent a non string value: 3","locations":[{"line":1,"column":15}]}]}
// expect: {"errors":[{"message":"Syntax Error: Expected Name, found <EOF>.","locations":[{"line":1,"column":9}]}]}
// expect: {"data":{"a":2,"b":5}}
// expect: {"data":{"numbers":[1,2,3]}}
// expect: {"errors":[{"message":"Must provide operation name if query contains multiple operations."}]}
// expect: {"errors":[{"message":"Variable \"$n\" of required type \"Int!\" was not provided.","locations":[{"line":1,"column":8}]}]}
// expect: {"data":{"user":{"id":"1"}}}
// expect: {"errors":[{"message":"Field \"user\" of type \"User!\" must have a selection of subfields. Did you mean \"user { ... }\"?","locations":[{"line":1,"column":3}]}]}
// expect: {"errors":[{"message":"boom 1-0","locations":[{"line":1,"column":35}],"path":["user","friends",0,"boom"]},{"message":"boom 1-1","locations":[{"line":1,"column":35}],"path":["user","friends",1,"boom"]}],"data":null}
// Queries and mutations: arguments with defaults, variables, fragments, aliases, @skip and
// @include, a thrown error as a field error, null propagation, validation and syntax errors.
import { objectType, Schema, type ID } from "std:graphql";

@objectType class User {
  id: ID = "";
  name: string = "";
  age: i64 = 0;
  nick: string | null = null;
  best: User | null = null;
  async friends(first: i64 = 2): Promise<User[]> {
    let out: User[] = [];
    for (let i = 0; i < first; i++) {
      let u = new User();
      u.id = this.id + "-" + String(i);
      u.name = "friend " + String(i);
      out.push(u);
    }
    return out;
  }
  boom(): string throws Missing {
    throw new Missing("boom " + this.id);
  }
}

class Missing extends Error {}

@objectType class Query {
  /** Says hello. */
  hello(name: string = "world"): string {
    return "hello " + name;
  }
  user(id: ID): User throws Missing {
    if (id === "0") throw new Missing("no user " + id);
    let u = new User();
    u.id = id;
    u.name = "fish";
    u.age = 3;
    return u;
  }
  numbers: i64[] = [1, 2, 3];
}

@objectType class Mutation {
  private count: Atomic<i64> = new Atomic(0);
  bump(by: i64): i64 {
    this.count.add(by);
    return this.count.load();
  }
}

async function show(schema: Ref<Schema>, source: string, variables: Json = null, operationName: string = "") {
  const r = await schema.execute(source, variables, operationName);
  console.log(JSON.stringify(r));
}

async function main(): Promise<void> throws JsonError {
  const schema = new Schema(new Query(), new Mutation());
  console.log(JSON.stringify(schema.sdl()));
  await show(schema, "{ hello(name: \"fish\") greeting: hello }");
  await show(schema, "query U($id: ID!) { user(id: $id) { id name ...F friends(first: 1) { name best { id } } } } fragment F on User { age nick __typename }", JSON.parse("{\"id\": 7}"));
  await show(schema, "{ user(id: \"0\") { id } hello }");
  await show(schema, "{ user(id: \"1\") { nope } }");
  await show(schema, "{ hello(name: 3) }");
  await show(schema, "{ hello ");
  await show(schema, "mutation { a: bump(by: 2) b: bump(by: 3) }");
  await show(schema, "query A { hello } query B { numbers }", null, "B");
  await show(schema, "query A { hello } query B { numbers }");
  await show(schema, "query ($n: Int!) { user(id: \"1\") { friends(first: $n) { id } } }");
  await show(schema, "{ user(id: \"1\") { name @skip(if: true) age @include(if: false) id } }");
  await show(schema, "{ user(id: \"1\") }");
  await show(schema, "{ hello user(id: \"1\") { friends { boom } } }");
}
// case: graphql_validation_and_http
// expect: {"errors":[{"message":"Cannot spread fragment \"A\" within itself.","locations":[{"line":1,"column":10}]},{"message":"Cannot spread fragment \"B\" within itself.","locations":[{"line":1,"column":39}]},{"message":"Fragment \"C\" is never used.","locations":[{"line":1,"column":68}]}]}
// expect: {"errors":[{"message":"Variable \"$y\" cannot be non-input type \"User\".","locations":[{"line":1,"column":17}]},{"message":"Variable \"$y\" is never used.","locations":[{"line":1,"column":17}]},{"message":"Variable \"$x\" of type \"Int\" used in position expecting type \"String!\".","locations":[{"line":1,"column":49}]},{"message":"Unknown fragment \"Nope\".","locations":[{"line":1,"column":29}]}]}
// expect: {"errors":[{"message":"Fields \"a\" conflict because \"hello\" and \"numbers\" are different fields. Use different aliases on the fields to fetch both if this was intentional.","locations":[{"line":1,"column":12}]},{"message":"Unknown argument \"x\" on field \"User.id\".","locations":[{"line":1,"column":40}]}]}
// expect: {"errors":[{"message":"Schema is not configured to execute subscription operation.","locations":[{"line":1,"column":1}]}]}
// expect: 200 application/json; charset=utf-8 {"data":{"hello":"hello web"}}
// expect: 200 {"data":{"numbers":[1,2,3]}}
// expect: 405 POST {"errors":[{"message":"Can only perform a mutation operation from a POST request."}]}
// expect: 400 {"errors":[{"message":"Cannot query field \"nope\" on type \"Query\".","locations":[{"line":1,"column":3}]}]}
// expect: 200
// expect: 400 {"errors":[{"message":"POST body must be a JSON object."}]}
// Validation rules over fragments, variables and field merging, and GraphQL over HTTP: a POST
// with variables, a GET query, a GET mutation refused, and the two response media types.
import { objectType, Schema, type ID } from "std:graphql";

@objectType class User {
  id: ID = "";
  name: string = "";
  age: i64 = 0;
  nick: string | null = null;
  best: User | null = null;
  async friends(first: i64 = 2): Promise<User[]> {
    let out: User[] = [];
    for (let i = 0; i < first; i++) {
      let u = new User();
      u.id = this.id + "-" + String(i);
      u.name = "friend " + String(i);
      out.push(u);
    }
    return out;
  }
  boom(): string throws Missing {
    throw new Missing("boom " + this.id);
  }
}

class Missing extends Error {}

@objectType class Query {
  /** Says hello. */
  hello(name: string = "world"): string {
    return "hello " + name;
  }
  user(id: ID): User throws Missing {
    if (id === "0") throw new Missing("no user " + id);
    let u = new User();
    u.id = id;
    u.name = "fish";
    u.age = 3;
    return u;
  }
  numbers: i64[] = [1, 2, 3];
}

@objectType class Mutation {
  private count: Atomic<i64> = new Atomic(0);
  bump(by: i64): i64 {
    this.count.add(by);
    return this.count.load();
  }
}

async function post(url: string, body: string, modern: boolean): Promise<Response> throws IoError | AbortError | TypeError {
  let h = new Headers();
  h.set("content-type", "application/json");
  if (modern) h.set("accept", "application/graphql-response+json");
  const r = await fetch(url, { method: "POST", headers: h, body });
  return r;
}

async function show(schema: Ref<Schema>, source: string) {
  const r = await schema.execute(source);
  console.log(JSON.stringify(r));
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | JsonError {
  const schema = new Schema(new Query(), new Mutation());
  await show(schema, "{ ...A } fragment A on Query { ...B } fragment B on Query { ...A } fragment C on Query { hello }");
  await show(schema, "query ($x: Int, $y: User) { ...Nope hello(name: $x) }");
  await show(schema, "{ a: hello a: numbers user(id: 1) { id(x: 1) } }");
  await show(schema, "subscription { hello }");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.all("/graphql", schema.handler());
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/graphql";
  const r1 = await post(url, "{\"query\": \"query ($n: String) { hello(name: $n) }\", \"variables\": {\"n\": \"web\"}}", false);
  const t1 = await r1.text();
  console.log(r1.status, r1.headers.get("content-type"), t1);
  const r2 = await fetch(url + "?query=" + "%7B%20numbers%20%7D");
  const t2 = await r2.text();
  console.log(r2.status, t2);
  const r3 = await fetch(url + "?query=" + "mutation%20%7B%20bump(by%3A%201)%20%7D");
  const t3 = await r3.text();
  console.log(r3.status, r3.headers.get("allow"), t3);
  const r4 = await post(url, "{\"query\": \"{ nope }\"}", true);
  const t4 = await r4.text();
  console.log(r4.status, t4);
  const r5 = await post(url, "{\"query\": \"{ nope }\"}", false);
  console.log(r5.status);
  const r6 = await post(url, "[1]", false);
  const t6 = await r6.text();
  console.log(r6.status, t6);
}
// case: graphql_bad_field_type
// error: 'Bag.when' has a type GraphQL can't carry yet
import { objectType } from "std:graphql";

@objectType class Bag {
  when: Map<string, i64> = new Map();
}

function main() {}
// case: graphql_object_argument
// error: 'Query.find(where)' is the object type 'Filter', which a GraphQL argument can't be
import { objectType } from "std:graphql";

@objectType class Filter {
  name: string = "";
}

@objectType class Query {
  find(where: Filter): string {
    return where.name;
  }
}

function main() {}
// case: graphql_abstract_types
// expect: "type Query {\n  everyone: [Node!]!\n  first: SearchResult!\n  me: Node!\n  node(id: ID!): Node\n  search(text: String!): [SearchResult!]!\n  maybe(found: Boolean!): SearchResult\n  byRole(role: Role! = ADMIN): String!\n  roles: [Role!]!\n}\n\n\"Has an id.\"\ninterface Node {\n  id: ID!\n}\n\nunion SearchResult = User | Post\n\ntype User implements Node {\n  id: ID!\n  name: String!\n  role: Role!\n}\n\nenum Role {\n  ADMIN\n  USER\n}\n\ntype Post implements Node {\n  id: ID!\n  title: String!\n}\n\ntype Mutation {\n  addPost(input: NewPost!): String!\n}\n\ninput NewPost {\n  tags: [String!]! = []\n  role: Role! = USER\n  title: String!\n  range: Range\n}\n\ninput Range {\n  from: Int! = 0\n  to: Int\n}\n"
// expect: {"data":{"everyone":[{"id":"1","__typename":"User","name":"ann","role":"ADMIN"},{"id":"2","__typename":"Post","title":"hello"}]}}
// expect: {"data":{"first":{"__typename":"Post","title":"first"},"me":{"id":"4"}}}
// expect: {"data":{"node":{"id":"2","title":"hello"},"none":null}}
// expect: {"data":{"search":[{"__typename":"User","name":"ann!"},{"__typename":"Post","title":"hello!"}]}}
// expect: {"data":{"maybe":{"name":"found"},"no":null}}
// expect: {"data":{"byRole":"role USER","other":"role ADMIN","roles":["ADMIN","USER"]}}
// expect: {"errors":[{"message":"Enum \"Role\" cannot represent non-enum value: \"USER\".","locations":[{"line":1,"column":16}]}]}
// expect: {"errors":[{"message":"Value \"OTHER\" does not exist in \"Role\" enum.","locations":[{"line":1,"column":16}]}]}
// expect: {"data":{"byRole":"role USER"}}
// expect: {"errors":[{"message":"Variable \"$r\" got invalid value \"NOPE\"; Value \"NOPE\" does not exist in \"Role\" enum.","locations":[{"line":1,"column":8}]}]}
// expect: {"data":{"addPost":"t 2 USER 0"}}
// expect: {"data":{"addPost":"v 0 ADMIN none"}}
// expect: {"errors":[{"message":"Field \"NewPost.title\" of required type \"String!\" was not provided.","locations":[{"line":1,"column":27}]}]}
// expect: {"errors":[{"message":"Field \"nope\" is not defined by type \"NewPost\".","locations":[{"line":1,"column":47}]}]}
// expect: {"errors":[{"message":"Cannot query field \"title\" on type \"SearchResult\".","locations":[{"line":1,"column":11}]}]}
// expect: {"errors":[{"message":"Fragment cannot be spread here as objects of type \"Node\" can never be of type \"Query\".","locations":[{"line":1,"column":8}]}]}
// A union of string literals as an enum, a union of @objectType classes as a union, an
// @interfaceType interface held as Dyns, and @inputType classes as arguments, with fragments on
// abstract types resolved by each object's own type.
import { objectType, inputType, interfaceType, Schema, type ID } from "std:graphql";

type Role = "ADMIN" | "USER";

/** Has an id. */
@interfaceType
interface Node {
  id: ID;
}

@objectType
class User implements Node {
  id: ID;
  name: string;
  role: Role;
  constructor(id: ID, name: string, role: Role) {
    this.id = id;
    this.name = name;
    this.role = role;
  }
}

@objectType
class Post implements Node {
  id: ID;
  title: string;
  constructor(id: ID, title: string) {
    this.id = id;
    this.title = title;
  }
}

type SearchResult = User | Post;

@inputType
class Range {
  from: i64 = 0;
  to?: i64;
}

@inputType
class NewPost {
  tags: string[] = [];
  role: Role = "USER";
  constructor(public title: string, public range: Range | null) {}
}

@objectType
class Query {
  everyone: Dyn<Node>[] = [new User("1", "ann", "ADMIN"), new Post("2", "hello")];
  first: SearchResult = new Post("3", "first");
  me: Dyn<Node> = new User("4", "me", "USER");
  node(id: ID): Dyn<Node> | null {
    if (id === "1") return new User("1", "ann", "ADMIN");
    if (id === "2") return new Post("2", "hello");
    return null;
  }
  search(text: string): SearchResult[] {
    return [new User("1", "ann" + text, "ADMIN"), new Post("2", "hello" + text)];
  }
  maybe(found: boolean): SearchResult | null {
    if (found) return new User("5", "found", "USER");
    return null;
  }
  byRole(role: Role = "ADMIN"): string {
    return "role " + role;
  }
  roles: Role[] = ["ADMIN", "USER"];
}

@objectType
class Mutation {
  addPost(input: NewPost): string {
    return input.title + " " + String(input.tags.length) + " " + input.role + " " + (input.range === null ? "none" : String(input.range.from));
  }
}

async function show(schema: Ref<Schema>, source: string, variables: Json = null) {
  const r = await schema.execute(source, variables);
  console.log(JSON.stringify(r));
}

async function main(): Promise<void> throws JsonError {
  const schema = new Schema(new Query(), new Mutation());
  console.log(JSON.stringify(schema.sdl()));
  await show(schema, "{ everyone { id __typename ... on User { name role } ... on Post { title } } }");
  await show(schema, "{ first { __typename ... on Post { title } } me { id } }");
  await show(schema, "{ node(id: \"2\") { id ... on Post { title } } none: node(id: \"9\") { id } }");
  await show(schema, "{ search(text: \"!\") { __typename ...U ...P } } fragment U on User { name } fragment P on Post { title }");
  await show(schema, "{ maybe(found: true) { ... on User { name } } no: maybe(found: false) { __typename } }");
  await show(schema, "{ byRole(role: USER) other: byRole roles }");
  await show(schema, "{ byRole(role: \"USER\") }");
  await show(schema, "{ byRole(role: OTHER) }");
  await show(schema, "query ($r: Role!) { byRole(role: $r) }", JSON.parse("{\"r\": \"USER\"}"));
  await show(schema, "query ($r: Role!) { byRole(role: $r) }", JSON.parse("{\"r\": \"NOPE\"}"));
  await show(schema, "mutation { addPost(input: { title: \"t\", tags: [\"a\", \"b\"], range: { to: 3 } }) }");
  await show(schema, "mutation ($p: NewPost!) { addPost(input: $p) }", JSON.parse("{\"p\": {\"title\": \"v\", \"role\": \"ADMIN\"}}"));
  await show(schema, "mutation { addPost(input: { tags: [] }) }");
  await show(schema, "mutation { addPost(input: { title: \"t\", nope: 1 }) }");
  await show(schema, "{ first { title } }");
  await show(schema, "{ me { ... on Query { roles } } }");
}
// case: graphql_interface_without_dyn
// error: 'Query.n' holds the interface 'Node' itself; a value of an @interfaceType interface is held as a 'Dyn<Node>'
import { objectType, interfaceType } from "std:graphql";

@interfaceType
interface Node {
  id: string;
}

@objectType class Query {
  n: Node | null = null;
}

function main() {}
// case: graphql_union_member_not_object
// error: 'Cat', a member of the union 'Pet', isn't an @objectType class
import { objectType } from "std:graphql";

class Cat {
  name: string = "";
}

@objectType class Dog {
  name: string = "";
}

type Pet = Cat | Dog;

@objectType class Query {
  pet: Pet = new Dog();
}

function main() {}
// case: graphql_enum_value_not_a_name
// error: 'Size' is an enum whose value "x-large" GraphQL can't name
import { objectType } from "std:graphql";

type Size = "small" | "x-large";

@objectType class Query {
  size: Size = "small";
}

function main() {}
// case: graphql_introspection
// expect: "type Query {\n  \"Says hello.\"\n  hello(name: String! = \"world\"): String!\n  user(id: ID!): User\n  search: [SearchResult!]!\n  role: Role!\n}\n\n\"A person.\"\ntype User implements Node {\n  id: ID!\n  name: String!\n  role: Role!\n}\n\n\"Has an id.\"\ninterface Node {\n  id: ID!\n}\n\nenum Role {\n  ADMIN\n  USER\n}\n\nunion SearchResult = User | Post\n\ntype Post implements Node {\n  id: ID!\n  title: String!\n}\n\ntype Mutation {\n  add(input: NewPost!, role: Role! = USER): String!\n}\n\ninput NewPost {\n  tags: [String!]! = []\n  title: String!\n}\n"
// expect: {"data":{"__schema":{"queryType":{"name":"Query"},"mutationType":{"name":"Mutation"},"subscriptionType":null,"types":[{"kind":"SCALAR","name":"String"},{"kind":"SCALAR","name":"Boolean"},{"kind":"SCALAR","name":"ID"},{"kind":"OBJECT","name":"Query"},{"kind":"OBJECT","name":"User"},{"kind":"INTERFACE","name":"Node"},{"kind":"ENUM","name":"Role"},{"kind":"UNION","name":"SearchResult"},{"kind":"OBJECT","name":"Post"},{"kind":"OBJECT","name":"Mutation"},{"kind":"INPUT_OBJECT","name":"NewPost"},{"kind":"OBJECT","name":"__Schema"},{"kind":"OBJECT","name":"__Type"},{"kind":"ENUM","name":"__TypeKind"},{"kind":"OBJECT","name":"__Field"},{"kind":"OBJECT","name":"__InputValue"},{"kind":"OBJECT","name":"__EnumValue"},{"kind":"OBJECT","name":"__Directive"},{"kind":"ENUM","name":"__DirectiveLocation"}]}}}
// expect: {"data":{"__type":{"kind":"OBJECT","name":"User","description":"A person.","interfaces":[{"name":"Node"}],"fields":[{"name":"id","type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"ID"}}},{"name":"name","type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"String"}}},{"name":"role","type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"ENUM","name":"Role"}}}]}}}
// expect: {"data":{"__type":{"fields":[{"name":"hello","description":"Says hello.","args":[{"name":"name","description":null,"defaultValue":"\"world\"","type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"String"}}}],"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"String","ofType":null}}},{"name":"user","description":null,"args":[{"name":"id","description":null,"defaultValue":null,"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"SCALAR","name":"ID"}}}],"type":{"kind":"OBJECT","name":"User","ofType":null}},{"name":"search","description":null,"args":[],"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"LIST","name":null,"ofType":{"kind":"NON_NULL","name":null,"ofType":{"kind":"UNION","name":"SearchResult"}}}}},{"name":"role","description":null,"args":[],"type":{"kind":"NON_NULL","name":null,"ofType":{"kind":"ENUM","name":"Role","ofType":null}}}]}}}
// expect: {"data":{"node":{"kind":"INTERFACE","possibleTypes":[{"name":"User"},{"name":"Post"}],"fields":[{"name":"id"}],"enumValues":null,"inputFields":null},"union":{"kind":"UNION","possibleTypes":[{"name":"User"},{"name":"Post"}],"fields":null}}}
// expect: {"data":{"role":{"kind":"ENUM","enumValues":[{"name":"ADMIN","description":null,"isDeprecated":false,"deprecationReason":null},{"name":"USER","description":null,"isDeprecated":false,"deprecationReason":null}]},"input":{"kind":"INPUT_OBJECT","inputFields":[{"name":"tags","defaultValue":"[]","type":{"kind":"NON_NULL"}},{"name":"title","defaultValue":null,"type":{"kind":"NON_NULL"}}]},"none":null,"float":null}}
// expect: {"data":{"__typename":"Mutation","add":"t USER"}}
// expect: {"data":{"__schema":{"directives":[{"name":"include","isRepeatable":false,"locations":["FIELD","FRAGMENT_SPREAD","INLINE_FRAGMENT"],"args":[{"name":"if","type":{"kind":"NON_NULL","ofType":{"name":"Boolean"}},"defaultValue":null}]},{"name":"skip","isRepeatable":false,"locations":["FIELD","FRAGMENT_SPREAD","INLINE_FRAGMENT"],"args":[{"name":"if","type":{"kind":"NON_NULL","ofType":{"name":"Boolean"}},"defaultValue":null}]},{"name":"deprecated","isRepeatable":false,"locations":["FIELD_DEFINITION","ARGUMENT_DEFINITION","INPUT_FIELD_DEFINITION","ENUM_VALUE"],"args":[{"name":"reason","type":{"kind":"SCALAR","ofType":null},"defaultValue":"\"No longer supported\""}]},{"name":"specifiedBy","isRepeatable":false,"locations":["SCALAR"],"args":[{"name":"url","type":{"kind":"NON_NULL","ofType":{"name":"String"}},"defaultValue":null}]}]}}}
// expect: {"errors":[{"message":"Cannot query field \"__schema\" on type \"User\".","locations":[{"line":1,"column":30}]}]}
// expect: {"errors":[{"message":"Cannot query field \"__schema\" on type \"Mutation\".","locations":[{"line":1,"column":12}]}]}
// expect: {"data":{"__type":{"name":"ID","kind":"SCALAR","description":"The `ID` scalar type represents a unique identifier, often used to refetch an object or as key for a cache. The ID type appears in a JSON response as a String; when serialized, the ID type is a String. Should not be presented as a human-readable string. When expected as an input type, any string (such as `\"4\"`) or integer (such as `4`) input value will be accepted as an ID.","specifiedByURL":null,"fields":null,"ofType":null}}}
// expect: true false
// GraphiQL's and codegen tools' introspection: __schema and __type answered from the schema's
// own types, with the introspection types, graphql-js's directives and the standard query.
import { objectType, inputType, interfaceType, Schema, type ID } from "std:graphql";

type Role = "ADMIN" | "USER";

/** Has an id. */
@interfaceType
interface Node {
  id: ID;
}

/** A person. */
@objectType
class User implements Node {
  id: ID;
  name: string;
  role: Role;
  constructor(id: ID, name: string, role: Role) {
    this.id = id;
    this.name = name;
    this.role = role;
  }
}

@objectType
class Post implements Node {
  id: ID;
  title: string;
  constructor(id: ID, title: string) {
    this.id = id;
    this.title = title;
  }
}

type SearchResult = User | Post;

@inputType
class NewPost {
  tags: string[] = [];
  constructor(public title: string) {}
}

@objectType
class Query {
  /** Says hello. */
  hello(name: string = "world"): string {
    return "hello " + name;
  }
  user(id: ID): User | null {
    return new User(id, "ann", "ADMIN");
  }
  search: SearchResult[] = [new Post("2", "hello")];
  role: Role = "ADMIN";
}

@objectType
class Mutation {
  add(input: NewPost, role: Role = "USER"): string {
    return input.title + " " + role;
  }
}

const INTROSPECTION = "query IntrospectionQuery { __schema { queryType { name } mutationType { name } subscriptionType { name } types { ...FullType } directives { name description locations args { ...InputValue } } } } fragment FullType on __Type { kind name description fields(includeDeprecated: true) { name description args { ...InputValue } type { ...TypeRef } isDeprecated deprecationReason } inputFields { ...InputValue } interfaces { ...TypeRef } enumValues(includeDeprecated: true) { name description isDeprecated deprecationReason } possibleTypes { ...TypeRef } } fragment InputValue on __InputValue { name description type { ...TypeRef } defaultValue } fragment TypeRef on __Type { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name } } } } } } } }";

async function show(schema: Ref<Schema>, source: string) {
  const r = await schema.execute(source);
  console.log(JSON.stringify(r));
}

async function main(): Promise<void> throws JsonError {
  const schema = new Schema(new Query(), new Mutation());
  console.log(JSON.stringify(schema.sdl()));
  await show(schema, "{ __schema { queryType { name } mutationType { name } subscriptionType { name } types { kind name } } }");
  await show(schema, "{ __type(name: \"User\") { kind name description interfaces { name } fields { name type { kind name ofType { kind name } } } } }");
  await show(schema, "{ __type(name: \"Query\") { fields { name description args { name description defaultValue type { kind name ofType { kind name } } } type { kind name ofType { kind name ofType { kind name ofType { kind name } } } } } } }");
  await show(schema, "{ node: __type(name: \"Node\") { kind possibleTypes { name } fields { name } enumValues { name } inputFields { name } } union: __type(name: \"SearchResult\") { kind possibleTypes { name } fields { name } } }");
  await show(schema, "{ role: __type(name: \"Role\") { kind enumValues { name description isDeprecated deprecationReason } } input: __type(name: \"NewPost\") { kind inputFields { name defaultValue type { kind } } } none: __type(name: \"Nope\") { name } float: __type(name: \"Float\") { name } }");
  await show(schema, "mutation { __typename add(input: { title: \"t\" }) }");
  await show(schema, "{ __schema { directives { name isRepeatable locations args { name type { kind ofType { name } } defaultValue } } } }");
  await show(schema, "{ hello user(id: \"1\") { name __schema { description } } }");
  await show(schema, "mutation { __schema { description } }");
  await show(schema, "{ __type(name: \"ID\") { name kind description specifiedByURL fields { name } ofType { name } } }");
  const full = JSON.stringify(await schema.execute(INTROSPECTION));
  console.log(full.length > 1000, full.includes("\"errors\""));
}
// case: graphql_add_type
// expect: {"errors":[{"message":"Unknown type \"User\".","locations":[{"line":1,"column":33}]}]}
// expect: "type Query {\n  node(id: ID!): Node\n}\n\ninterface Node {\n  id: ID!\n}\n\ntype User implements Node {\n  id: ID!\n  name: String!\n}\n"
// expect: {"data":{"node":{"id":"1","__typename":"User","name":"ann"},"none":null}}
// expect: {"data":{"__type":{"possibleTypes":[{"name":"User"}]}}}
// A class only an interface field gives is unknown to the schema until addType adds it.
import { objectType, interfaceType, Schema, type ID } from "std:graphql";

@interfaceType
interface Node {
  id: ID;
}

@objectType
class User implements Node {
  id: ID;
  name: string;
  constructor(id: ID, name: string) {
    this.id = id;
    this.name = name;
  }
}

@objectType
class Query {
  node(id: ID): Dyn<Node> | null {
    if (id === "1") return new User("1", "ann");
    return null;
  }
}

async function show(schema: Ref<Schema>, source: string) {
  const r = await schema.execute(source);
  console.log(JSON.stringify(r));
}

const NODE = "{ node(id: \"1\") { id __typename ... on User { name } } none: node(id: \"2\") { id } }";

async function main() {
  const before = new Schema(new Query());
  await show(before, NODE);
  let schema = new Schema(new Query());
  schema.addType<User>();
  console.log(JSON.stringify(schema.sdl()));
  await show(schema, NODE);
  await show(schema, "{ __type(name: \"Node\") { possibleTypes { name } } }");
}

// case: graphql_dataloader
// expect: batch [1,2,3]
// expect: {"data":{"posts":[{"title":"a","author":{"name":"user 1"}},{"title":"b","author":{"name":"user 2"}},{"title":"c","author":{"name":"user 1"}},{"title":"d","author":{"name":"user 3"}}]}}
// expect: batch [3,9]
// expect: batch [1,2]
// expect: {"errors":[{"message":"no user 9","locations":[{"line":1,"column":27}],"path":["b"]}],"data":{"a":{"name":"user 3"},"b":null,"c":{"id":3},"posts":[{"title":"a","author":{"id":1}},{"title":"b","author":{"id":2}},{"title":"c","author":{"id":1}},{"title":"d","author":{"id":3}}]}}
// expect: batch [1]
// expect: batch [2]
// expect: {"data":{"a":{"name":"user 1"},"b":{"name":"user 2"},"c":{"name":"user 1"}}}
// expect: batch [5]
// expect: user 5
// The loads of one level go to the batcher together, once each, and are cached for the rest of the
// request: a later level loads only what it hasn't, the next request starts afresh, mutation root
// fields batch one at a time, and a load outside a request is a batch of its own.
import { objectType, Schema, DataLoader } from "std:graphql";

@objectType class User {
  id: i64;
  name: string;
  constructor(id: i64) {
    this.id = id;
    this.name = "user " + String(id);
  }
}

class UserBatch {
  async batch(ids: i64[]): Promise<(User | Error)[]> {
    console.log("batch " + JSON.stringify(ids));
    let out: (User | Error)[] = [];
    for (const id of ids) {
      if (id === 9) out.push(new Error("no user 9"));
      else out.push(new User(id));
    }
    return out;
  }
}

@objectType class Post {
  title: string;
  #author: i64;
  #users: DataLoader<i64, User>;
  constructor(title: string, author: i64, users: DataLoader<i64, User>) {
    this.title = title;
    this.#author = author;
    this.#users = users;
  }
  async author(): Promise<User> throws Error {
    const u = await this.#users.load(this.#author);
    return u;
  }
}

@objectType class Query {
  #users: DataLoader<i64, User>;
  constructor(users: DataLoader<i64, User>) {
    this.#users = users;
  }
  posts(): Post[] {
    return [new Post("a", 1, this.#users.clone()), new Post("b", 2, this.#users.clone()), new Post("c", 1, this.#users.clone()), new Post("d", 3, this.#users.clone())];
  }
  async user(id: i64): Promise<User | null> throws Error {
    const u = await this.#users.load(id);
    return u;
  }
}

async function show(schema: Ref<Schema>, source: string) {
  const r = await schema.execute(source);
  console.log(JSON.stringify(r));
}

async function main() {
  const users = new DataLoader<i64, User>(new UserBatch());
  const schema = new Schema(new Query(users.clone()));
  await show(schema, "{ posts { title author { name } } }");
  await show(schema, "{ a: user(id: 3) { name } b: user(id: 9) { name } c: user(id: 3) { id } posts { title author { id } } }");
  const both = new Schema(new Query(users.clone()), new Query(users.clone()));
  await show(both, "mutation { a: user(id: 1) { name } b: user(id: 2) { name } c: user(id: 1) { name } }");
  try {
    const outside = await users.load(5);
    console.log(outside.name);
  } catch (e) {
    console.log(e.message);
  }
}
// case: graphql_subscriptions
// expect: {"errors":[{"message":"Subscriptions are not supported over HTTP; serve them over WebSocket with Schema.ws()."}]}
// expect: {"data":{"__schema":{"subscriptionType":{"name":"Subscription"}}}}
// expect: {"errors":[{"message":"Subscription \"S\" must not select an introspection top level field.","locations":[{"line":1,"column":54}]}]}
// expect: "type Query {\n  hello: String!\n}\n\ntype Subscription {\n  ticks(to: Int!): Int!\n  messages(room: String!): Message!\n  boom: String!\n  forever: Int!\n}\n\ntype Message {\n  room: String!\n  text: String!\n}\n"
// expect: HTTP/1.1 101 Switching Protocols
// expect: close 4406 Subprotocol not acceptable
// expect: HTTP/1.1 101 Switching Protocols graphql-transport-ws
// expect: close 4401 Unauthorized
// expect: HTTP/1.1 101 Switching Protocols graphql-transport-ws
// expect: {"type":"connection_ack"}
// expect: close 4429 Too many initialisation requests
// expect: HTTP/1.1 101 Switching Protocols graphql-transport-ws
// expect: close 4400 Invalid message received
// expect: HTTP/1.1 101 Switching Protocols graphql-transport-ws
// expect: close 4408 Connection initialisation timeout
// expect: HTTP/1.1 101 Switching Protocols graphql-transport-ws
// expect: {"type":"pong","payload":{"n":1}}
// expect: {"type":"connection_ack"}
// expect: {"id":"v","type":"next","payload":{"errors":[{"message":"Variable \"$n\" got invalid value \"x\"; Int cannot represent non-integer value: \"x\"","locations":[{"line":1,"column":15}]}]}}
// expect: {"id":"v","type":"complete"}
// expect: {"id":"u","type":"error","payload":[{"message":"Unable to identify operation"}]}
// expect: {"id":"p","type":"error","payload":[{"message":"Syntax Error: Expected Name, found <EOF>.","locations":[{"line":1,"column":8}]}]}
// expect: {"id":"1","type":"next","payload":{"data":{"ticks":0}}}
// expect: {"id":"1","type":"next","payload":{"data":{"ticks":1}}}
// expect: {"id":"1","type":"next","payload":{"data":{"ticks":2}}}
// expect: {"id":"1","type":"complete"}
// expect: {"id":"2","type":"next","payload":{"data":{"messages":{"room":"lobby","text":"hi"}}}}
// expect: {"id":"2","type":"next","payload":{"data":{"messages":{"room":"lobby","text":"bye"}}}}
// expect: {"id":"2","type":"complete"}
// expect: {"id":"3","type":"next","payload":{"data":{"hello":"hello"}}}
// expect: {"id":"3","type":"complete"}
// expect: {"id":"4","type":"error","payload":[{"message":"Anonymous Subscription must select only one top level field.","locations":[{"line":1,"column":29}]}]}
// expect: {"id":"5","type":"next","payload":{"data":{"boom":"one"}}}
// expect: {"id":"5","type":"error","payload":[{"message":"the feed broke","locations":[{"line":1,"column":16}],"path":["boom"]}]}
// expect: {"id":"6","type":"next","payload":{"data":{"forever":0}}}
// expect: {"id":"6","type":"next","payload":{"data":{"hello":"hello"}}}
// expect: {"id":"6","type":"complete"}
// expect: {"id":"7","type":"next","payload":{"data":{"forever":0}}}
// expect: close 4409 Subscriber for 7 already exists
// A subscription root's fields are methods giving an AsyncGenerator, each value yielded an event
// run against the operation's selection. Schema.ws() serves them over the graphql-ws protocol
// through Router.ws, with queries and mutations too, closing the connection with the protocol's
// codes when a client breaks its rules.
import { objectType, Schema } from "std:graphql";

class Boom extends Error {}

@objectType class Message {
  room: string;
  text: string;
  constructor(room: string, text: string) {
    this.room = room;
    this.text = text;
  }
}

@objectType class Query {
  hello(): string {
    return "hello";
  }
}

@objectType class Subscription {
  async *ticks(to: i64): AsyncGenerator<i64> {
    for (let i = 0; i < to; i++) {
      await sleep(1);
      yield i;
    }
  }
  async *messages(room: string): AsyncGenerator<Message> {
    yield new Message(room, "hi");
    yield new Message(room, "bye");
  }
  async *boom(): AsyncGenerator<string> throws Boom {
    yield "one";
    throw new Boom("the feed broke");
  }
  async *forever(): AsyncGenerator<i64> {
    let i = 0;
    while (true) {
      yield i;
      i++;
      await sleep(1000);
    }
  }
}

// A graphql-ws client written here from the protocol and RFC 6455: frames sent masked with a zero
// key, and the server's read one at a time.
class Client {
  sock: TcpStream;
  buf: u8[] = [];
  constructor(sock: TcpStream) {
    this.sock = sock;
  }
}

async function more(c: Mut<Client>): Promise<boolean> throws IoError | AbortError {
  const got = await c.sock.read(65536, AbortSignal.timeout(5000));
  if (got.length === 0) return false;
  for (const b of got) c.buf.push(b);
  return true;
}

async function open(port: i64, protocol: string): Promise<Client> throws IoError | AbortError {
  const sock = await TcpStream.connect("127.0.0.1", port);
  let c = new Client(sock);
  let head = "GET /graphql HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n";
  if (protocol.length > 0) head += "Sec-WebSocket-Protocol: " + protocol + "\r\n";
  await c.sock.write(new TextEncoder().encode(head + "\r\n"));
  while (true) {
    const text = new TextDecoder().decode(c.buf);
    const end = text.indexOf("\r\n\r\n");
    if (end >= 0) {
      const lines = text.slice(0, end).split("\r\n");
      let shown = lines[0].clone();
      for (const l of lines) if (l.toLowerCase().startsWith("sec-websocket-protocol:")) shown += " " + l.slice(23).trim();
      console.log(shown);
      c.buf = c.buf.slice(end + 4);
      return c;
    }
    const got = await more(c);
    if (!got) return c;
  }
}

async function send(c: Mut<Client>, text: string): Promise<void> throws IoError | AbortError {
  const payload = new TextEncoder().encode(text);
  let frame: u8[] = [0x81];
  if (payload.length < 126) frame.push((0x80 | payload.length) as u8);
  else {
    frame.push(0xfe);
    frame.push((payload.length >> 8) as u8);
    frame.push((payload.length & 0xff) as u8);
  }
  for (let i = 0; i < 4; i++) frame.push(0);
  for (const b of payload) frame.push(b);
  await c.sock.write(frame);
}

// The next text message, or the close the server sent as "close <code> <reason>".
async function receive(c: Mut<Client>): Promise<string> throws IoError | AbortError {
  while (true) {
    if (c.buf.length >= 2) {
      const opcode = (c.buf[0] & 0x0f) as i64;
      let length = (c.buf[1] & 0x7f) as i64;
      let at: i64 = 2;
      if (length === 126 && c.buf.length >= 4) {
        length = ((c.buf[2] as i64) << 8) | (c.buf[3] as i64);
        at = 4;
      }
      if ((c.buf.length as i64) >= at + length) {
        const payload = c.buf.slice(at, at + length);
        c.buf = c.buf.slice(at + length);
        if (opcode === 1) return new TextDecoder().decode(payload);
        if (opcode === 8) {
          const code = ((payload[0] as i64) << 8) | (payload[1] as i64);
          return "close " + String(code) + " " + new TextDecoder().decode(payload.slice(2));
        }
        continue;
      }
    }
    const got = await more(c);
    if (!got) return "ended";
  }
}

async function talk(c: Mut<Client>, text: string, replies: i64): Promise<void> throws IoError | AbortError {
  await send(c, text);
  for (let i = 0; i < replies; i++) {
    const r = await receive(c);
    console.log(r);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const schema = new Schema(new Query(), undefined, new Subscription());
  const r1 = await schema.execute("subscription { ticks(to: 1) }");
  console.log(JSON.stringify(r1));
  const r2 = await schema.execute("{ __schema { subscriptionType { name } } }");
  console.log(JSON.stringify(r2));
  const r3 = await schema.execute("subscription S { ...F } fragment F on Subscription { __typename }");
  console.log(JSON.stringify(r3));
  console.log(JSON.stringify(schema.sdl()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.ws("/graphql", schema.ws(), { protocols: ["graphql-transport-ws"] });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  let plain = await open(port, "");
  const plainGot = await receive(plain);
  console.log(plainGot);
  let early = await open(port, "graphql-transport-ws");
  await talk(early, "{\"id\":\"1\",\"type\":\"subscribe\",\"payload\":{\"query\":\"{ hello }\"}}", 1);
  let twice = await open(port, "graphql-transport-ws");
  await talk(twice, "{\"type\":\"connection_init\"}", 1);
  await talk(twice, "{\"type\":\"connection_init\"}", 1);
  let bad = await open(port, "graphql-transport-ws");
  await talk(bad, "{\"type\":\"subscribe\"}", 1);
  let late = await open(port, "graphql-transport-ws");
  const lateGot = await receive(late);
  console.log(lateGot);
  let c = await open(port, "graphql-transport-ws");
  await talk(c, "{\"type\":\"ping\",\"payload\":{\"n\":1}}", 1);
  await talk(c, "{\"type\":\"connection_init\"}", 1);
  await talk(c, "{\"id\":\"v\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription ($n: Int!) { ticks(to: $n) }\",\"variables\":{\"n\":\"x\"}}}", 2);
  await talk(c, "{\"id\":\"u\",\"type\":\"subscribe\",\"payload\":{\"query\":\"query A { hello } query B { hello }\"}}", 1);
  await talk(c, "{\"id\":\"p\",\"type\":\"subscribe\",\"payload\":{\"query\":\"{ hello\"}}", 1);
  await talk(c, "{\"id\":\"1\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription ($n: Int!) { ticks(to: $n) }\",\"variables\":{\"n\":3}}}", 4);
  await talk(c, "{\"id\":\"2\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { messages(room: \\\"lobby\\\") { room text } }\"}}", 3);
  await talk(c, "{\"id\":\"3\",\"type\":\"subscribe\",\"payload\":{\"query\":\"{ hello }\"}}", 2);
  await talk(c, "{\"id\":\"4\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { ticks(to: 1) hello: ticks(to: 2) }\"}}", 1);
  await talk(c, "{\"id\":\"5\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { boom }\"}}", 2);
  await talk(c, "{\"id\":\"6\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { forever }\"}}", 1);
  await send(c, "{\"id\":\"6\",\"type\":\"complete\"}");
  await talk(c, "{\"id\":\"6\",\"type\":\"subscribe\",\"payload\":{\"query\":\"{ hello }\"}}", 2);
  await talk(c, "{\"id\":\"7\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { forever }\"}}", 1);
  await talk(c, "{\"id\":\"7\",\"type\":\"subscribe\",\"payload\":{\"query\":\"subscription { forever }\"}}", 1);
}
// case: graphql_loader_batch_dropped
// expect: batch [1,2]
// expect: batch [2]
// expect: {"data":{"quick":"late","user":"u2"}}
// The load running a batch is dropped before the batch ends: a load waiting on it asks again.
import { objectType, Schema, DataLoader } from "std:graphql";
import { withTimeout } from "std:async";
class Slow {
  async batch(ids: i64[]): Promise<(string | Error)[]> {
    console.log("batch " + JSON.stringify(ids));
    if (ids.length > 1) await sleep(50);
    let out: (string | Error)[] = [];
    for (const id of ids) out.push("u" + String(id));
    return out;
  }
}
@objectType class Query {
  #users: DataLoader<i64, string>;
  constructor(users: DataLoader<i64, string>) { this.#users = users; }
  async quick(id: i64): Promise<string> {
    try { return await withTimeout(got(this.#users.clone(), id), 5); } catch (e) { return "late"; }
  }
  async user(id: i64): Promise<string> throws Error { return await this.#users.load(id); }
}
async function got(l: DataLoader<i64, string>, id: i64): Promise<string> {
  try { return await l.load(id); } catch (e) { return e.message; }
}
async function main() {
  const schema = new Schema(new Query(new DataLoader<i64, string>(new Slow())));
  console.log(JSON.stringify(await schema.execute("{ quick(id: 1) user(id: 2) }")));
}
// case: graphql_subscription_panics
// expect: {"type":"connection_ack"}
// expect: {"id":"1","type":"next","payload":{"data":{"ticks":10}}}
// expect: {"id":"1","type":"error","payload":[{"message":"Internal server error"}]}
// expect: {"id":"1","type":"error","payload":[{"message":"Internal server error"}]}
// expect: {"id":"1","type":"next","payload":{"data":{"hello":2}}}
// expect: {"id":"1","type":"complete"}
// expect: done
// A resolver that panics ends its operation with an error, and the client may use the id again.
import { objectType, Schema } from "std:graphql";
@objectType class Query { hello(n: i64): i64 { return 10 / n; } }
@objectType class Subscription {
  async *ticks(to: i64): AsyncGenerator<i64> { for (let i = to; i >= 0; i--) { await sleep(1); yield 10 / i; } }
}
async function main(): Promise<void> throws IoError {
  const schema = new Schema(new Query(), undefined, new Subscription());
  let app = new Router();
  app.ws("/g", schema.ws(), { protocols: ["graphql-transport-ws"] });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (req) => await app.handle(req));
  const ws = new WebSocket("ws://127.0.0.1:" + String(server.port) + "/g", { protocols: ["graphql-transport-ws"] });
  await ws.opened();
  ws.send('{"type":"connection_init"}');
  ws.send('{"id":"1","type":"subscribe","payload":{"query":"subscription { ticks(to: 1) }"}}');
  let n = 0;
  for await (const m of ws) {
    if (typeof m === "string") console.log(m);
    n++;
    if (n === 3) ws.send('{"id":"1","type":"subscribe","payload":{"query":"{ hello(n: 0) }"}}');
    if (n === 4) ws.send('{"id":"1","type":"subscribe","payload":{"query":"{ hello(n: 5) }"}}');
    if (n === 6) ws.close();
  }
  console.log("done");
}

// case: graphql_loader_waiters_after_drop
// expect: batch [1,2,3,4]
// expect: batch [2,3,4]
// expect: {"data":{"quick":"late","a":"u2","b":null,"c":"u4"}}
// expect: batch [2,3]
// expect: {"data":{"a":"u2","b":null}}
// Loads of different keys waiting on a dropped batch ask again together, and the loader serves the
// next request.
import { objectType, Schema, DataLoader } from "std:graphql";
import { withTimeout } from "std:async";
class Users {
  async batch(ids: i64[]): Promise<(string | null | Error)[]> {
    console.log("batch " + JSON.stringify(ids));
    if (ids[0] === 1) await sleep(2000);
    let out: (string | null | Error)[] = [];
    for (const id of ids) out.push(id === 3 ? null : "u" + String(id));
    return out;
  }
}
@objectType
class Query {
  #users: DataLoader<i64, string | null>;
  constructor(users: DataLoader<i64, string | null>) {
    this.#users = users;
  }
  async quick(id: i64): Promise<string | null> {
    try {
      return await withTimeout(got(this.#users.clone(), id), 20);
    } catch (_e) {
      return "late";
    }
  }
  async user(id: i64): Promise<string | null> throws Error {
    return await this.#users.load(id);
  }
}
async function got(l: DataLoader<i64, string | null>, id: i64): Promise<string | null> {
  try {
    return await l.load(id);
  } catch (e) {
    return e.message;
  }
}
async function main() {
  const schema = new Schema(new Query(new DataLoader<i64, string | null>(new Users())));
  console.log(JSON.stringify(await schema.execute("{ quick(id: 1) a: user(id: 2) b: user(id: 3) c: user(id: 4) }")));
  console.log(JSON.stringify(await schema.execute("{ a: user(id: 2) b: user(id: 3) }")));
}
// case: graphql_nesting_limit
// expect: selections: Syntax Error: The document nests over 512 levels deep.
// expect: inline fragments: Syntax Error: The document nests over 512 levels deep.
// expect: list: Syntax Error: The document nests over 512 levels deep.
// expect: object: Syntax Error: The document nests over 512 levels deep.
// expect: type: Syntax Error: The document nests over 512 levels deep.
// expect: unclosed: Syntax Error: The document nests over 512 levels deep.
// expect: fragments: The response nests over 512 levels deep.
// expect: 500 deep: no error
// A request nesting past the limit is answered with an error, where the parser would otherwise run
// out of stack and take the server down; fragments spreading one another nest the response the same.
import { objectType, Schema } from "std:graphql";
@objectType class User {
  id: string = "u";
  tags(xs: i64[][] = []): i64 { return xs.length as i64; }
  next(): User { return new User(); }
}
@objectType class Query {
  user(): User { return new User(); }
}
async function show(schema: Ref<Schema>, label: string, source: string) {
  const r = JSON.stringify(await schema.execute(source));
  const found = r.match(/"message":"([^"]*)"/);
  console.log(label + ":", found !== null ? found[1] : "no error");
}
async function main(): Promise<void> {
  const schema = new Schema(new Query(), undefined, undefined, { maxDepth: 10000, maxComplexity: 1000000 });
  const n: usize = 200000;
  await show(schema, "selections", "{ user " + "{ next ".repeat(n) + "{ id }" + "}".repeat(n + 1));
  await show(schema, "inline fragments", "{ user { " + "... { ".repeat(n) + "id " + "}".repeat(n + 2));
  await show(schema, "list", "{ user { tags(xs: " + "[".repeat(n) + "]".repeat(n) + ") } }");
  await show(schema, "object", "{ user { tags(xs: " + "{a:".repeat(n) + "1" + "}".repeat(n) + ") } }");
  await show(schema, "type", "query($v: " + "[".repeat(n) + "Int" + "]".repeat(n) + ") { user { id } }");
  await show(schema, "unclosed", "{ user { tags(xs: " + "[".repeat(n));
  let chain = "{ user { ...F0 } }";
  for (let i = 0; i < 6; i++) chain += " fragment F" + String(i) + " on User { " + "next { ".repeat(100) + "...F" + String(i + 1) + " }".repeat(101);
  await show(schema, "fragments", chain + " fragment F6 on User { id }");
  await show(schema, "500 deep", "{ user " + "{ next ".repeat(500) + "{ id }" + "}".repeat(501));
}
// case: graphql_response_limit
// expect: 90 items of 10 fields: no error
// expect: doubling: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a list variable copied: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a list variable used once: no error
// expect: many lists: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a repeated field: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: selections skipped for each object: no error
// expect: skipped at each doubling: no error
// expect: errors far down: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a long key: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a long key in error paths: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a long string copied: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a long string variable copied: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: a long string used once: no error
// expect: ran 1
// expect: ran 2
// expect: a mutation cut off: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows. Fields of the mutation before that may already have run.
// expect: a mutation never begun: data null, The response takes over 1000 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: maxFields 3, 3 taken: {"data":{"a":0,"b":0,"c":0}}
// expect: maxFields 3, 4 taken: {"errors":[{"message":"The response takes over 3 fields, list items and argument values, the most the schema's maxFields option allows."}],"data":null}
// expect: the largest maxFields: {"data":{"sum":2}}
// expect: the smallest maxFields: data null, The response takes over 0 fields, list items and argument values, the most the schema's maxFields option allows.
// expect: {"type":"connection_ack"}
// expect: {"id":"1","type":"next","payload":{"data":{"rows":[1,2]}}}
// expect: {"id":"1","type":"next","payload":{"errors":[{"message":"The response takes over 3 fields, list items and argument values, the most the schema's maxFields option allows."}],"data":null}}
// expect: {"id":"1","type":"next","payload":{"data":{"rows":[1]}}}
// expect: {"id":"1","type":"complete"}
// A small request can ask for a response that doubles at each level, or has a list, a long string or
// a long key copied for each field. Each is refused while it is counted, before the memory is taken.
import { objectType, Schema } from "std:graphql";
@objectType class Item { a: i64 = 1; b: string = "b"; }
@objectType class User {
  id: string = "u";
  next(): User { return new User(); }
  len(s: string): i64 { return s.length as i64; }
  bad(): string throws Error { throw new Error("bad"); }
}
@objectType class Query {
  user(): User { return new User(); }
  users(n: i64): User[] { return new Array(n as usize).fill(0).map((_x: i64): User => new User()); }
  items(n: i64): Item[] { return new Array(n as usize).fill(0).map((_x: i64): Item => new Item()); }
  sum(xs: i64[] = []): i64 { return xs.length as i64; }
  len(s: string): i64 { return s.length as i64; }
}
@objectType class Mutation {
  step(k: i64): i64[] { console.log("ran", k); return new Array(k === 2 ? 1000 : 1).fill(k); }
}
@objectType class Subscription {
  async *rows(): AsyncGenerator<i64[]> { yield [1, 2]; yield [1, 2, 3]; yield [1]; }
}
async function show(schema: Ref<Schema>, label: string, source: string, variables: Json = null) {
  const r = JSON.stringify(await schema.execute(source, variables));
  const found = r.match(/"message":"([^"]*)"/);
  console.log(label + ":", found === null ? "no error" : (r.endsWith('"data":null}') ? "data null, " : "data, ") + found[1]);
}
function doubling(levels: i64, last: string): string {
  let doc = "";
  for (let i = 0; i < levels; i++) {
    const next = "next { ...F" + String(i + 1) + " }";
    doc += " fragment F" + String(i) + " on User { a: " + next + " b: " + next + " }";
  }
  return doc + " fragment F" + String(levels) + " on User { " + last + " }";
}
function aliases(n: i64, field: string): string {
  let doc = "";
  for (let i = 0; i < n; i++) doc += " a" + String(i) + ": " + field;
  return doc;
}
async function main(): Promise<void> throws IoError {
  const schema = new Schema(new Query(), new Mutation(), undefined, { maxFields: 1000, maxDepth: 10000, maxComplexity: 1000000 });
  await show(schema, "90 items of 10 fields", "{ items(n: 90) {" + aliases(10, "a") + " } }");
  await show(schema, "doubling", "{ user { ...F0 } }" + doubling(9, "id"));
  let xs: Json[] = [];
  for (let i = 0; i < 1200; i++) xs.push(1);
  let vars = new Map<string, Json>();
  vars.set("xs", xs);
  await show(schema, "a list variable copied", "query($xs: [Int!]!) {" + aliases(3, "sum(xs: $xs)") + " }", vars.clone());
  await show(schema, "a list variable used once", "query($xs: [Int!]!) { sum(xs: $xs) }", vars);
  await show(schema, "many lists", "{" + aliases(6, "items(n: 200) { a }") + " }");
  await show(schema, "a repeated field", "{ items(n: 50) { " + "a ".repeat(30) + "} }");
  const skipped = "id @skip(if: true) ".repeat(50);
  await show(schema, "selections skipped for each object", "{ users(n: 300) { " + skipped + "id } }");
  await show(schema, "skipped at each doubling", "{ user { ...F0 } }" + doubling(6, skipped + "id"));
  await show(schema, "errors far down", "{ user { " + "next { ".repeat(60) + "...F0" + " }".repeat(62) + doubling(4, "bad"));
  const long = "k".repeat(6400);
  await show(schema, "a long key", "{ users(n: 10) { " + long + ": id } }");
  await show(schema, "a long key in error paths", "{ " + long + ": users(n: 10) { bad } }");
  await show(schema, "a long string copied", "{ user { ...F0 } } fragment F0 on User { " + aliases(12, "next { ...F1 }") + " } fragment F1 on User { len(s: \"" + long + "\") }");
  let texts = new Map<string, Json>();
  texts.set("s", long);
  await show(schema, "a long string variable copied", "query($s: String!) {" + aliases(12, "len(s: $s)") + " }", texts);
  await show(schema, "a long string used once", "{ len(s: \"" + long.repeat(20) + "\") }");
  await show(schema, "a mutation cut off", "mutation { a: step(k: 1) b: step(k: 2) c: step(k: 3) }");
  await show(schema, "a mutation never begun", "mutation {" + aliases(1001, "step(k: 1)") + " }");
  const small = new Schema(new Query(), undefined, new Subscription(), { maxFields: 3 });
  console.log("maxFields 3, 3 taken:", JSON.stringify(await small.execute("{ a: sum b: sum c: sum }")));
  console.log("maxFields 3, 4 taken:", JSON.stringify(await small.execute("{ a: sum b: sum c: sum d: sum }")));
  const largest = new Schema(new Query(), undefined, undefined, { maxFields: 9223372036854775807 });
  console.log("the largest maxFields:", JSON.stringify(await largest.execute("{ sum(xs: [1, 2]) }")));
  const smallest = new Schema(new Query(), undefined, undefined, { maxFields: -9223372036854775807 });
  await show(smallest, "the smallest maxFields", "{ sum }");
  let app = new Router();
  app.ws("/g", small.ws(), { protocols: ["graphql-transport-ws"] });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (req) => await app.handle(req));
  const ws = new WebSocket("ws://127.0.0.1:" + String(server.port) + "/g", { protocols: ["graphql-transport-ws"] });
  await ws.opened();
  ws.send('{"type":"connection_init"}');
  ws.send('{"id":"1","type":"subscribe","payload":{"query":"subscription { rows }"}}');
  let n = 0;
  for await (const m of ws) {
    if (typeof m === "string") console.log(m);
    n++;
    if (n === 5) ws.close();
  }
}
// case: graphql_large_documents
// expect: chain: 0 errors
// expect: loop: 2001 errors, first Cannot spread fragment "F0" within itself.
// expect: into a loop: 3 errors, first Cannot spread fragment "B" within itself.
// expect: aliases: 0 errors
// expect: variables: 2000 errors, first Variable "$v0" is not defined.
// expect: arguments: 1999 errors, first There can be only one argument named "n".
// expect: shared: over a mebibyte of errors is cut off: Too many validation errors, error limit reached. Validation aborted.
// Checking and running a request takes time in proportion to its size, so a request of a few
// hundred kilobytes can't hold the server for minutes.
import { objectType, Schema } from "std:graphql";
@objectType class User {
  id: string = "u";
  f(n: i64 = 0): i64 { return n; }
  next(): User { return new User(); }
}
@objectType class Query {
  user(): User { return new User(); }
}
function each(n: i64, f: (i: i64) => string): string {
  let out = "";
  for (let i = 0; i < n; i++) out += f(i) + " ";
  return out;
}
async function errors(schema: Ref<Schema>, source: string): Promise<string[]> {
  const r = await schema.execute(source);
  let out: string[] = [];
  if (!(r instanceof Map)) return out;
  const found = r.get("errors");
  if (Array.isArray(found))
    for (const e of found) {
      const message = e instanceof Map ? e.get("message") : undefined;
      if (typeof message === "string") out.push(message.clone());
    }
  return out;
}
async function show(schema: Ref<Schema>, label: string, source: string) {
  const es = await errors(schema, source);
  console.log(label + ":", es.length, es.length > 0 ? "errors, first " + es[0] : "errors");
}
async function main(): Promise<void> {
  const schema = new Schema(new Query(), undefined, undefined, { maxDepth: 10000, maxComplexity: 1000000 });
  const n = 2000;
  const chain = "{ user { ...F0 } } " + each(n, (i) => `fragment F${i} on User { id ...F${i + 1} }`) + `fragment F${n} on User { `;
  await show(schema, "chain", chain + "id }");
  await show(schema, "loop", chain + "...F0 }");
  await show(schema, "into a loop", "{ user { ...A } } fragment A on User { ...B } fragment B on User { ...C ...D } fragment C on User { ...B } fragment D on User { id next { ...D } }");
  await show(schema, "aliases", "{ user { " + each(5 * n, (i) => `a${i}: id`) + "} }");
  await show(schema, "variables", "{ user { " + each(n, (i) => `a${i}: f(n: $v${i})`) + "} }");
  await show(schema, "arguments", "{ user { f(" + each(n, (_i) => "n: 1") + ") } }");
  const shared = await errors(schema, each(n, (i) => `query Q${i} { user { ...F } }`) + "fragment F on User { " + each(n, (i) => `a${i}: f(n: $v)`) + "}");
  console.log("shared:", shared.length > 10000 && shared.length < 30000 ? "over a mebibyte of errors is cut off:" : "unexpected", shared[shared.length - 1]);
}

// Loading many keys in one request takes time by how many there are, not by their square.
// case: graphql_loader_many_keys
// expect: batch of 10000
// expect: 188910
// expect: in time
import { objectType, Schema, DataLoader } from "std:graphql";
class Names {
  async batch(ids: i64[]): Promise<(string | Error)[]> {
    console.log("batch of", ids.length);
    let out: (string | Error)[] = [];
    for (const id of ids) out.push("u" + String(id));
    return out;
  }
}
@objectType
class Post {
  #id: i64;
  #names: DataLoader<i64, string>;
  constructor(id: i64, names: DataLoader<i64, string>) {
    this.#id = id;
    this.#names = names;
  }
  async author(): Promise<string> throws Error {
    return await this.#names.load(this.#id);
  }
}
@objectType
class Query {
  #names: DataLoader<i64, string>;
  constructor(names: DataLoader<i64, string>) {
    this.#names = names;
  }
  posts(): Post[] {
    let out: Post[] = [];
    for (let i = 0; i < 10000; i++) out.push(new Post(i, this.#names.clone()));
    return out;
  }
}
async function main() {
  const schema = new Schema(new Query(new DataLoader<i64, string>(new Names())));
  const from = performance.now();
  const r = JSON.stringify(await schema.execute("{ posts { author } }"));
  const took = performance.now() - from;
  console.log(r.length);
  console.log(took < 5000.0 ? "in time" : `took ${took} ms`);
}

// A task a resolver left running loads after its request ended, and the next request is answered.
// case: graphql_loader_after_its_request
// expect: {"data":{"go":"ok"}}
// expect: later u7
// expect: later p
// expect: {"data":{"go":"ok"}}
// expect: later u7
// expect: later p
import { objectType, Schema, DataLoader } from "std:graphql";
class Names {
  async batch(ids: i64[]): Promise<(string | Error)[]> {
    let out: (string | Error)[] = [];
    for (const id of ids) out.push("u" + String(id));
    return out;
  }
}
async function later(names: DataLoader<i64, string>, done: Channel<i64>): Promise<void> {
  await sleep(20);
  try {
    console.log("later", await names.load(7));
    names.clear(7);
    names.clearAll();
    names.prime(8, "p");
    console.log("later", await names.load(8));
  } catch (e) {
    console.log(e.message);
  }
  await done.send(1);
}
@objectType
class Query {
  #names: DataLoader<i64, string>;
  #done: Channel<i64>;
  constructor(names: DataLoader<i64, string>, done: Channel<i64>) {
    this.#names = names;
    this.#done = done;
  }
  async go(): Promise<string> {
    spawn(later(this.#names.clone(), this.#done.clone()));
    return "ok";
  }
}
async function main() {
  const done = new Channel<i64>(1);
  const schema = new Schema(new Query(new DataLoader<i64, string>(new Names()), done.clone()));
  for (let i = 0; i < 2; i++) {
    console.log(JSON.stringify(await schema.execute("{ go }")));
    const _ended = await done.receive();
  }
}

// A cached value's disposer may use a loader, this one or another, while an ended request's go.
// case: graphql_loader_value_whose_disposer_loads
// expect: ok
// expect: disposed
// expect: ok
// expect: disposed
// expect: ok
import { objectType, Schema, DataLoader } from "std:graphql";
class Uses {
  names: Lock<DataLoader<i64, i64> | null> = new Lock<DataLoader<i64, i64> | null>(null);
  files: Lock<DataLoader<i64, shared<{ file: File }>[]> | null> = new Lock<DataLoader<i64, shared<{ file: File }>[]> | null>(null);
}
class File {
  #uses: shared<{ all: Uses }>;
  constructor(uses: shared<{ all: Uses }>) {
    this.#uses = uses;
  }
  [Symbol.dispose](): void {
    const names = this.#uses.all.names.update((x) => x.clone());
    if (names === null) return;
    names.prime(1, 1);
    const files = this.#uses.all.files.update((x) => x.clone());
    if (files !== null) files.clear(1);
    console.log("disposed");
  }
}
class Files {
  #uses: shared<{ all: Uses }>;
  constructor(uses: shared<{ all: Uses }>) {
    this.#uses = uses;
  }
  async batch(ids: i64[]): Promise<(shared<{ file: File }>[] | Error)[]> {
    let out: (shared<{ file: File }>[] | Error)[] = [];
    for (const _id of ids) out.push([shared({ file: new File(this.#uses.clone()) })]);
    return out;
  }
}
class Names {
  async batch(ids: i64[]): Promise<(i64 | Error)[]> {
    let out: (i64 | Error)[] = [];
    for (const id of ids) out.push(id);
    return out;
  }
}
@objectType
class Query {
  #files: DataLoader<i64, shared<{ file: File }>[]>;
  constructor(files: DataLoader<i64, shared<{ file: File }>[]>) {
    this.#files = files;
  }
  async read(): Promise<string> throws Error {
    const _file = await this.#files.load(1);
    return "ok";
  }
}
async function main() {
  const uses = shared({ all: new Uses() });
  const files = new DataLoader<i64, shared<{ file: File }>[]>(new Files(uses.clone()));
  uses.all.names.update((x) => {
    x = new DataLoader<i64, i64>(new Names());
  });
  uses.all.files.update((x) => {
    x = files.clone();
  });
  const schema = new Schema(new Query(files.clone()));
  for (let i = 0; i < 3; i++) {
    const answer = JSON.stringify(await schema.execute("{ read }"));
    console.log(answer.includes("ok") ? "ok" : answer);
  }
  uses.all.names.update((x) => {
    x = null;
  });
  uses.all.files.update((x) => {
    x = null;
  });
}
// case: graphql_loader_null_outside_a_request
// expect: [ null, 'two', null ] null
// A batch may give null for a key, as for one it didn't find.
import { DataLoader } from "std:graphql";
class NameBatch {
  async batch(ids: i64[]): Promise<(string | null | Error)[]> {
    return ids.map((id): string | null | Error => (id === 2 ? "two" : null));
  }
}
async function main() {
  const names = new DataLoader<i64, string | null>(new NameBatch());
  try {
    console.log(await names.loadMany([1, 2, 3]), await names.load(1));
  } catch (e) {
    console.log(e.message);
  }
}
