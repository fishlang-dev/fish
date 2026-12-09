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
