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
// error: 'Query.find(where)' is an object, which a GraphQL argument can't be yet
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
