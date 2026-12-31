// Unit tests for std:graphql query depth and complexity limits:
// default limits passing standard introspection, depth and complexity rejection before any
// resolver runs, alias amplification, named/nested/inline fragment expansion, cyclic fragment
// rejection, list size multipliers with overflow protection, custom fieldCosts and overrides,
// all verified under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  fishc,
  read,
  removed,
  root,
  scratch,
  write,
} from "./support.fsh";

function writeGraphqlModule(dir: string): void {
  const parts = [
    "src/std/modules/graphql-parse.fsh",
    "src/std/modules/graphql-validate.fsh",
    "src/std/modules/graphql-loader.fsh",
    "src/std/modules/graphql-execute.fsh",
    "src/std/modules/graphql-introspect.fsh",
    "src/std/modules/graphql-ws.fsh",
    "src/std/modules/graphql.fsh",
  ];
  let combined = "";
  for (const p of parts) {
    combined += read(join(root(), p)) + "\n";
  }
  write(join(dir, "graphql_mod.fsh"), combined);
}

function runUnderLeaks(dir: string, name: string, source: string): void {
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "graphql-limits-test"\nversion = "0.1.0"\n`,
  );
  const file = join(dir, name);
  const bin = join(dir, "runner");
  write(file, source);
  const built = fishc(dir, ["build", "--leaks", file, "-o", bin]);
  if (built.code !== 0) {
    assert(
      false,
      `${name} failed to build (exit ${built.code}):\nstdout:\n${built.out}\nstderr:\n${built.err}`,
    );
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", bin], { cwd: dir });
  const decoder = new TextDecoder();
  const out = decoder.decode(run.stdout);
  const err = decoder.decode(run.stderr);
  if (run.status !== 0 || err.length > 0) {
    assert(
      false,
      `${name} failed under FISH_LEAKS=1 (exit ${run.status ?? -1}):\nstdout:\n${out}\nstderr:\n${err}`,
    );
  }
}

test("std:graphql query depth and complexity limits under FISH_LEAKS=1", () => {
  const dir = scratch("fish-graphql-limits-");
  try {
    writeGraphqlModule(dir);
    runUnderLeaks(
      dir,
      "suite.fsh",
      `import {
  objectType,
  Schema,
  GqlTypes,
  GqlError,
  parseGraphql,
  checkGraphqlLimits,
  GQL_DEFAULT_MAX_DEPTH,
  GQL_DEFAULT_MAX_COMPLEXITY,
  GQL_DEFAULT_LIST_SIZE,
  type ID,
} from "./graphql_mod.fsh";

class Counter {
  calls: Atomic<i64> = new Atomic(0);
}

@objectType class Comment {
  text: string = "hi";
}

@objectType class Post {
  title: string = "hello";
  comments(first: i64 = 10, limit: i64 = 10): Comment[] {
    let c = new Comment();
    return [c];
  }
}

@objectType class Node {
  id: ID = "1";
  private counter: shared<Counter>;
  constructor(counter: shared<Counter>) {
    this.counter = counter;
  }
  child(): Node {
    this.counter.calls.add(1);
    return new Node(this.counter.clone());
  }
}

@objectType class User {
  id: ID = "u1";
  name: string = "alice";
  private counter: shared<Counter>;
  constructor(counter: shared<Counter>) {
    this.counter = counter;
  }
  posts(first: i64 = 10, limit: i64 = 10, take: i64 = 10, last: i64 = 10): Post[] {
    this.counter.calls.add(1);
    return [new Post()];
  }
  best(): User {
    this.counter.calls.add(1);
    return new User(this.counter.clone());
  }
}

@objectType class Query {
  private counter: shared<Counter>;
  constructor(counter: shared<Counter>) {
    this.counter = counter;
  }
  ping(): string {
    this.counter.calls.add(1);
    return "pong";
  }
  user(): User {
    this.counter.calls.add(1);
    return new User(this.counter.clone());
  }
  users(first: i64 = 10, limit: i64 = 10, take: i64 = 10, last: i64 = 10): User[] {
    this.counter.calls.add(1);
    return [new User(this.counter.clone())];
  }
  node(): Node {
    this.counter.calls.add(1);
    return new Node(this.counter.clone());
  }
  expensive(): string {
    this.counter.calls.add(1);
    return "ok";
  }
}

function firstError(res: Ref<Json>): string {
  if (!(res instanceof Map)) return "";
  const errs = res.get("errors");
  if (!Array.isArray(errs) || errs.length === 0) return "";
  const first = errs[0].clone();
  if (!(first instanceof Map)) return "";
  const msg = first.get("message");
  return typeof msg === "string" ? msg.clone() : "";
}

function hasData(res: Ref<Json>): boolean {
  if (!(res instanceof Map)) return false;
  return res.get("data") !== undefined;
}

async function main(): Promise<void> throws JsonError | GqlError {
  assert(GQL_DEFAULT_MAX_DEPTH === 15, "default maxDepth");
  assert(GQL_DEFAULT_MAX_COMPLEXITY === 100000, "default maxComplexity");
  assert(GQL_DEFAULT_LIST_SIZE === 10, "default listSize");

  // 1. Default limits allow standard introspection queries.
  const c1 = shared(new Counter());
  const defaultSchema = new Schema(new Query(c1.clone()));
  const intro1 = await defaultSchema.execute(
    "{ __schema { types { name fields { name args { name type { name ofType { name ofType { name } } } } } } } }",
  );
  assert(firstError(intro1) === "", "introspection should pass: " + firstError(intro1));
  assert(hasData(intro1), "introspection should return data");

  const fullIntro = await defaultSchema.execute(
    "query IntrospectionQuery { __schema { queryType { name } mutationType { name } subscriptionType { name } types { ...FullType } directives { name description locations args { ...InputValue } } } } fragment FullType on __Type { kind name description fields(includeDeprecated: true) { name description args { ...InputValue } type { ...TypeRef } isDeprecated deprecationReason } inputFields { ...InputValue } interfaces { ...TypeRef } enumValues(includeDeprecated: true) { name description isDeprecated deprecationReason } possibleTypes { ...TypeRef } } fragment InputValue on __InputValue { name description type { ...TypeRef } defaultValue } fragment TypeRef on __Type { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name ofType { kind name } } } } } } } }",
  );
  assert(firstError(fullIntro) === "", "full introspection should pass: " + firstError(fullIntro));
  assert(hasData(fullIntro), "full introspection should return data");

  // 2. Deep query exceeding maxDepth is rejected BEFORE any resolver runs.
  const c2 = shared(new Counter());
  const depthDefaultSchema = new Schema(new Query(c2.clone()));
  const tooDeepDefault =
    "{ node " + "{ child ".repeat(15) + "{ id }" + "}".repeat(16);
  const rDeepDef = await depthDefaultSchema.execute(tooDeepDefault);
  const errDeepDef = firstError(rDeepDef);
  assert(errDeepDef.includes("depth"), "expected depth error, got: " + errDeepDef);
  assert(!hasData(rDeepDef), "rejected deep query must have no data");
  assert(c2.calls.load() === 0, "resolver must not run on depth rejection, got " + String(c2.calls.load()));

  const c3 = shared(new Counter());
  const shallowSchema = new Schema(new Query(c3.clone()), undefined, undefined, {
    maxDepth: 3,
  });
  const okDepth3 = await shallowSchema.execute("{ node { child { id } } }");
  assert(firstError(okDepth3) === "", "depth 3 should pass: " + firstError(okDepth3));
  assert(c3.calls.load() === 2, "depth 3 should invoke 2 resolvers");

  c3.calls.store(0);
  const badDepth4 = await shallowSchema.execute("{ node { child { child { id } } } }");
  const errDepth4 = firstError(badDepth4);
  assert(errDepth4.includes("depth") && errDepth4.includes("4") && errDepth4.includes("3"), "expected depth 4 > 3 error, got: " + errDepth4);
  assert(!hasData(badDepth4), "depth 4 rejected must have no data");
  assert(c3.calls.load() === 0, "resolver must not run on custom maxDepth rejection");

  // 3. Alias amplification exceeding maxComplexity is rejected BEFORE any resolver runs.
  const c4 = shared(new Counter());
  const aliasSchema = new Schema(new Query(c4.clone()), undefined, undefined, {
    maxComplexity: 200,
    defaultListSize: 10,
  });
  let aliasFields = "";
  for (let i = 1; i <= 50; i++) {
    aliasFields += " a" + String(i) + ": users { id }";
  }
  const rAlias = await aliasSchema.execute("{" + aliasFields + " }");
  const errAlias = firstError(rAlias);
  assert(errAlias.includes("complexity"), "expected complexity error for aliases, got: " + errAlias);
  assert(!hasData(rAlias), "alias amplification must have no data");
  assert(c4.calls.load() === 0, "resolver must not run on alias amplification rejection");

  // Small alias query within limit succeeds.
  const rAliasOk = await aliasSchema.execute("{ a1: users { id } a2: users { id } }");
  assert(firstError(rAliasOk) === "", "small alias query should pass: " + firstError(rAliasOk));
  assert(c4.calls.load() === 2, "small alias query should invoke 2 resolvers");

  // 4. Fragment expansion (reused, nested, inline) counted accurately for depth & complexity.
  const c5 = shared(new Counter());
  const fragSchema = new Schema(new Query(c5.clone()), undefined, undefined, {
    maxDepth: 4,
    maxComplexity: 20,
  });
  // Reused fragment: F has 2 fields (cost 2). 3x user { ...F } = 3 * (1 + 2) = 9 (passes).
  const rFragOk = await fragSchema.execute(
    "{ u1: user { ...F } u2: user { ...F } u3: user { ...F } } fragment F on User { id name }",
  );
  assert(firstError(rFragOk) === "", "reused fragment within limit should pass: " + firstError(rFragOk));
  assert(c5.calls.load() === 3, "reused fragment ok should invoke 3 resolvers");

  // 7x user { ...F } = 7 * 3 = 21 > 20 (rejected before any resolver runs).
  c5.calls.store(0);
  const rFragTooMany = await fragSchema.execute(
    "{ u1: user { ...F } u2: user { ...F } u3: user { ...F } u4: user { ...F } u5: user { ...F } u6: user { ...F } u7: user { ...F } } fragment F on User { id name }",
  );
  const errFragComp = firstError(rFragTooMany);
  assert(errFragComp.includes("complexity") && errFragComp.includes("21"), "expected complexity 21 error, got: " + errFragComp);
  assert(c5.calls.load() === 0, "resolver must not run on fragment complexity rejection");

  // Nested fragments exceeding depth 4: user(1) -> best(2) -> best(3) -> best(4) -> id(5)
  c5.calls.store(0);
  const rFragDeep = await fragSchema.execute(
    "{ user { ...F1 } } fragment F1 on User { best { ...F2 } } fragment F2 on User { best { best { id } } }",
  );
  const errFragDeep = firstError(rFragDeep);
  assert(errFragDeep.includes("depth") && errFragDeep.includes("5"), "expected depth 5 error for nested fragments, got: " + errFragDeep);
  assert(c5.calls.load() === 0, "resolver must not run on nested fragment depth rejection");

  // Inline fragments counted for depth and complexity.
  c5.calls.store(0);
  const rInlineDeep = await fragSchema.execute(
    "{ user { ... on User { best { ... { best { best { id } } } } } } }",
  );
  const errInlineDeep = firstError(rInlineDeep);
  assert(errInlineDeep.includes("depth") && errInlineDeep.includes("5"), "expected depth 5 error for inline fragments, got: " + errInlineDeep);
  assert(c5.calls.load() === 0, "resolver must not run on inline fragment depth rejection");

  // Cyclic fragments rejected cleanly via Schema.execute AND direct checkGraphqlLimits.
  c5.calls.store(0);
  const cyclicSrc =
    "{ ...A } fragment A on Query { ...B } fragment B on Query { ...A }";
  const rCyclic = await fragSchema.execute(cyclicSrc);
  const errCyclic = firstError(rCyclic);
  assert(errCyclic.includes("Cannot spread fragment"), "expected cyclic fragment error, got: " + errCyclic);
  assert(c5.calls.load() === 0, "resolver must not run on cyclic fragment");

  const cyclicDoc = parseGraphql(cyclicSrc);
  const emptyVars = new Map<string, Json>();
  const emptyCosts = new Map<string, i64>();
  let reg = new GqlTypes();
  const qSample = new Query(c5.clone());
  qSample.__gqlTypes(reg);
  const directCyclicErrs = checkGraphqlLimits(
    cyclicDoc,
    cyclicDoc.operations[0],
    "Query",
    reg,
    emptyVars,
    15,
    100000,
    10,
    emptyCosts,
  );
  assert(
    directCyclicErrs.length > 0 && directCyclicErrs[0].message.includes("Cannot spread fragment"),
    "direct checkGraphqlLimits must reject cyclic fragments",
  );

  // 5. List size argument multipliers (literal, variable, take/limit/last, overflow safety).
  // users(first: 100) { posts(first: 50) { title } }
  // cost = 1 + 100 * (1 + 50 * 1) = 5101
  const c6 = shared(new Counter());
  const exactListSchema = new Schema(new Query(c6.clone()), undefined, undefined, {
    maxComplexity: 5101,
  });
  const rListExact = await exactListSchema.execute(
    "{ users(first: 100) { posts(first: 50) { title } } }",
  );
  assert(firstError(rListExact) === "", "exact complexity 5101 should pass: " + firstError(rListExact));
  assert(c6.calls.load() === 2, "exact list query should invoke 2 resolvers");

  const c7 = shared(new Counter());
  const tightListSchema = new Schema(new Query(c7.clone()), undefined, undefined, {
    maxComplexity: 5100,
  });
  const rListOver = await tightListSchema.execute(
    "{ users(first: 100) { posts(first: 50) { title } } }",
  );
  const errListOver = firstError(rListOver);
  assert(errListOver.includes("complexity") && errListOver.includes("5101"), "expected complexity 5101 > 5100 error, got: " + errListOver);
  assert(c7.calls.load() === 0, "resolver must not run on list complexity rejection");

  // Variable list size multiplier and limit/take/last argument names.
  const rListVar = await tightListSchema.execute(
    "query($n: Int!, $m: Int!) { users(take: $n) { posts(limit: $m) { title } } }",
    JSON.parse('{"n": 100, "m": 50}'),
  );
  assert(firstError(rListVar).includes("5101"), "expected complexity 5101 with variables, got: " + firstError(rListVar));
  assert(c7.calls.load() === 0, "resolver must not run on variable list complexity rejection");

  // Non-positive list arguments (first: -1, first: 0) and mixed arguments (first: 0, limit: 100)
  // must never zero out subtree complexity or bypass maxComplexity.
  const rNegBypass = await tightListSchema.execute(
    "{ users(first: -1) { posts(first: 1000) { title } } }",
  );
  const errNegBypass = firstError(rNegBypass);
  assert(
    errNegBypass.includes("complexity") && errNegBypass.includes("10011"),
    "first: -1 must fall back to defaultListSize and reject (10011 > 5100), got: " + errNegBypass,
  );
  assert(c7.calls.load() === 0, "resolver must not run on first: -1 complexity rejection");

  const rZeroBypass = await tightListSchema.execute(
    "{ users(first: 0) { posts(first: 1000) { title } } }",
  );
  const errZeroBypass = firstError(rZeroBypass);
  assert(
    errZeroBypass.includes("complexity") && errZeroBypass.includes("10011"),
    "first: 0 must fall back to defaultListSize and reject (10011 > 5100), got: " + errZeroBypass,
  );
  assert(c7.calls.load() === 0, "resolver must not run on first: 0 complexity rejection");

  const rMixedBypass = await tightListSchema.execute(
    "{ users(first: 0, limit: 100) { posts(first: 50) { title } } }",
  );
  const errMixedBypass = firstError(rMixedBypass);
  assert(
    errMixedBypass.includes("complexity") && errMixedBypass.includes("5101"),
    "first: 0, limit: 100 must take max multiplier 100 (5101 > 5100), got: " + errMixedBypass,
  );
  assert(c7.calls.load() === 0, "resolver must not run on mixed first/limit complexity rejection");

  // Extreme list multipliers must not overflow i64 or panic.
  const c8 = shared(new Counter());
  const overflowSchema = new Schema(new Query(c8.clone()), undefined, undefined, {
    maxComplexity: 1000000,
  });
  const rOverflow = await overflowSchema.execute(
    "{ users(first: 2147483647) { posts(first: 2147483647) { comments(first: 2147483647) { text } } } }",
  );
  const errOverflow = firstError(rOverflow);
  assert(errOverflow.includes("complexity"), "expected complexity error on huge list multipliers, got: " + errOverflow);
  assert(c8.calls.load() === 0, "resolver must not run on overflow-protected list rejection");

  // 6. Custom overrides: maxCost alias, fieldCosts (qualified and bare), @skip/@include.
  const c9 = shared(new Counter());
  let costs = new Map<string, i64>();
  costs.set("Query.expensive", 50);
  costs.set("ping", 10);
  const customSchema = new Schema(new Query(c9.clone()), undefined, undefined, {
    maxCost: 40,
    fieldCosts: costs,
  });
  const rExp = await customSchema.execute("{ expensive }");
  assert(firstError(rExp).includes("50") && firstError(rExp).includes("40"), "expected fieldCosts 50 > 40 error, got: " + firstError(rExp));
  assert(c9.calls.load() === 0, "resolver must not run on fieldCosts rejection");

  const rPingOk = await customSchema.execute("{ a: ping b: ping c: ping d: ping }");
  assert(firstError(rPingOk) === "", "4x ping (cost 40) should pass: " + firstError(rPingOk));
  assert(c9.calls.load() === 4, "4x ping should invoke 4 resolvers");

  c9.calls.store(0);
  const rSkipOk = await customSchema.execute("{ expensive @skip(if: true) ping }");
  assert(firstError(rSkipOk) === "", "skipped expensive field should pass: " + firstError(rSkipOk));
  assert(c9.calls.load() === 1, "only ping should run when expensive is skipped");
}
`,
    );
  } finally {
    removed(dir);
  }
});
