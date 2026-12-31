import {
  ZodError,
  ZodType,
  type SafeParseResult,
  type ZodIssue,
} from "../../src/std/modules/zod.fsh";
import { parse } from "../../src/parser.fsh";
import { migrateRoutes } from "../../src/routes.fsh";
import { findingsIn } from "../../src/survey.fsh";
import { lowerZod } from "../../src/zod.fsh";

type Address = {
  city: string & MinLength<1> & MaxLength<20>;
};

type User = {
  name: string & MinLength<1> & MaxLength<8>;
  age: i64 & Range<0, 150>;
  score: f64;
  admin: boolean;
  tags: (string & MaxLength<3>)[];
  role: "owner" | "guest";
  nick?: string;
  manager: string | null;
  home: Address;
};

type Shape =
  | { kind: "circle"; radius: f64 }
  | { kind: "square"; side: f64 };

function jsonOf(text: string): Json {
  try {
    return JSON.parse(text);
  } catch (e) {
    assert(false, e.message);
    return null;
  }
}

test("safeParse returns success and data for valid Json across schema shapes", () => {
  const userSchema = new ZodType<User>();
  const raw = jsonOf(
    `{"name": "ann", "age": 30, "score": 1.5, "admin": true, "tags": ["a", "bc"], "role": "owner", "manager": null, "home": {"city": "Oslo"}}`,
  );
  const res: SafeParseResult<User> = userSchema.safeParse(raw);
  assert(res.success, "valid user should succeed");
  if (res.success) {
    assert((res.data.name as string) === "ann", "name");
    assert(res.data.age === 30, "age");
    assert(res.data.score === 1.5, "score");
    assert(res.data.admin === true, "admin");
    assert(
      res.data.tags.length === 2 && (res.data.tags[1]! as string) === "bc",
      "tags",
    );
    assert(res.data.role === "owner", "role");
    assert(res.data.nick === undefined, "optional nick");
    assert(res.data.manager === null, "nullable manager");
    assert((res.data.home.city as string) === "Oslo", "nested city");
  }

  const shapeSchema = new ZodType<Shape>();
  const circle = shapeSchema.safeParse(jsonOf(`{"kind": "circle", "radius": 2}`));
  assert(circle.success, "union circle");
  if (circle.success) {
    assert(circle.data.kind === "circle", "circle kind");
  }

  const tupleSchema = new ZodType<[string, boolean]>();
  const pair = tupleSchema.safeParse(jsonOf(`["ok", true]`));
  assert(pair.success, "tuple");
  if (pair.success) {
    assert(pair.data[0] === "ok" && pair.data[1] === true, "tuple values");
  }

  const recordSchema = new ZodType<Record<string, i64>>();
  const scores = recordSchema.safeParse(jsonOf(`{"ann": 3, "bob": 4}`));
  assert(scores.success, "record");
  if (scores.success) {
    assert(scores.data["bob"] === 4, "record entry");
  }
});

test("safeParse returns ZodError with accurate path, code and message without throwing", () => {
  const userSchema = new ZodType<User>();

  // Number refinement too_big at nested field
  const tooOld = userSchema.safeParse(
    jsonOf(
      `{"name": "bob", "age": 151, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": "ann", "home": {"city": "Rome"}}`,
    ),
  );
  assert(!tooOld.success, "age 151 fails");
  if (!tooOld.success) {
    assert(tooOld.error instanceof ZodError, "instanceof ZodError");
    assert(tooOld.error.issues.length === 1, "one issue");
    const issue: Ref<ZodIssue> = tooOld.error.issues[0]!;
    assert(issue.code === "too_big", `expected too_big, got ${issue.code}`);
    assert(issue.path.length === 1 && issue.path[0] === "age", "path is [age]");
    assert(issue.message.includes("0 to 150"), issue.message);
  }

  // Number refinement too_small
  const negativeAge = userSchema.safeParse(
    jsonOf(
      `{"name": "bob", "age": -1, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": "ann", "home": {"city": "Rome"}}`,
    ),
  );
  assert(!negativeAge.success, "age -1 fails");
  if (!negativeAge.success) {
    const issue: Ref<ZodIssue> = negativeAge.error.issues[0]!;
    assert(issue.code === "too_small", `expected too_small, got ${issue.code}`);
    assert(issue.path.length === 1 && issue.path[0] === "age", "path [age]");
  }

  // String refinement too_big at array element path
  const longTag = userSchema.safeParse(
    jsonOf(
      `{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": ["ok", "long"], "role": "guest", "manager": null, "home": {"city": "Rome"}}`,
    ),
  );
  assert(!longTag.success, "tag too long fails");
  if (!longTag.success) {
    const issue: Ref<ZodIssue> = longTag.error.issues[0]!;
    assert(issue.code === "too_big", `expected too_big, got ${issue.code}`);
    assert(
      issue.path.length === 2 && issue.path[0] === "tags" && issue.path[1] === 1,
      "path is [tags, 1]",
    );
  }

  // String refinement too_small at nested object field
  const emptyCity = userSchema.safeParse(
    jsonOf(
      `{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": null, "home": {"city": ""}}`,
    ),
  );
  assert(!emptyCity.success, "empty city fails");
  if (!emptyCity.success) {
    const issue: Ref<ZodIssue> = emptyCity.error.issues[0]!;
    assert(issue.code === "too_small", `expected too_small, got ${issue.code}`);
    assert(
      issue.path.length === 2 &&
        issue.path[0] === "home" &&
        issue.path[1] === "city",
      "path is [home, city]",
    );
  }

  // Missing required nested field
  const missingCity = userSchema.safeParse(
    jsonOf(
      `{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": null, "home": {}}`,
    ),
  );
  assert(!missingCity.success, "missing city fails");
  if (!missingCity.success) {
    const issue: Ref<ZodIssue> = missingCity.error.issues[0]!;
    assert(
      issue.code === "invalid_type",
      `expected invalid_type, got ${issue.code}`,
    );
    assert(issue.message === "Required", `expected Required, got ${issue.message}`);
    assert(
      issue.path.length === 2 &&
        issue.path[0] === "home" &&
        issue.path[1] === "city",
      "missing field path is [home, city]",
    );
  }

  // Invalid enum value
  const badRole = userSchema.safeParse(
    jsonOf(
      `{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": [], "role": "admin", "manager": null, "home": {"city": "Rome"}}`,
    ),
  );
  assert(!badRole.success, "bad role fails");
  if (!badRole.success) {
    const issue: Ref<ZodIssue> = badRole.error.issues[0]!;
    assert(
      issue.code === "invalid_enum_value",
      `expected invalid_enum_value, got ${issue.code}`,
    );
    assert(issue.path.length === 1 && issue.path[0] === "role", "path [role]");
  }

  // Invalid literal
  const litSchema = new ZodType<"admin">();
  const badLit = litSchema.safeParse(jsonOf(`"guest"`));
  assert(!badLit.success, "bad literal fails");
  if (!badLit.success) {
    const issue: Ref<ZodIssue> = badLit.error.issues[0]!;
    assert(
      issue.code === "invalid_literal",
      `expected invalid_literal, got ${issue.code}`,
    );
    assert(issue.path.length === 0, "root path");
  }

  // Invalid union
  const unionSchema = new ZodType<string | f64>();
  const badUnion = unionSchema.safeParse(jsonOf(`true`));
  assert(!badUnion.success, "bad union fails");
  if (!badUnion.success) {
    const issue: Ref<ZodIssue> = badUnion.error.issues[0]!;
    assert(
      issue.code === "invalid_union",
      `expected invalid_union, got ${issue.code}`,
    );
    assert(issue.path.length === 0, "root path");
  }

  // Non-integer float for an integer field: "<num> doesn't fit i64 at $.age"
  const intObjSchema = new ZodType<{ age: i64 }>();
  const floatAge = intObjSchema.safeParse(jsonOf(`{"age": 1.5}`));
  assert(!floatAge.success, "float for int field fails");
  if (!floatAge.success) {
    const issue: Ref<ZodIssue> = floatAge.error.issues[0]!;
    assert(
      issue.code === "invalid_type",
      `expected invalid_type, got ${issue.code}`,
    );
    assert(
      issue.path.length === 1 && issue.path[0] === "age",
      "float int path is [age]",
    );
    const flat = floatAge.error.flatten();
    assert(flat.formErrors.length === 0, "no formErrors for float age");
    const ageErrs = flat.fieldErrors["age"];
    assert(ageErrs !== undefined && ageErrs.length === 1, "age in fieldErrors");
  }

  // Invalid primitive type
  const strSchema = new ZodType<string>();
  const badStr = strSchema.safeParse(jsonOf(`42`));
  assert(!badStr.success, "number for string fails");
  if (!badStr.success) {
    const issue: Ref<ZodIssue> = badStr.error.issues[0]!;
    assert(
      issue.code === "invalid_type",
      `expected invalid_type, got ${issue.code}`,
    );
    assert(issue.path.length === 0, "root path");
  }
});

test("ZodError.flatten separates root formErrors and per-field fieldErrors", () => {
  // Root error -> formErrors
  const strSchema = new ZodType<string>();
  const rootRes = strSchema.safeParse(jsonOf(`123`));
  assert(!rootRes.success, "root error");
  if (!rootRes.success) {
    const flat = rootRes.error.flatten();
    assert(flat.formErrors.length === 1, "one formError");
    assert(Object.keys(flat.fieldErrors).length === 0, "no fieldErrors");
  }

  // Nested field error -> grouped under top-level key
  const userSchema = new ZodType<User>();
  const fieldRes = userSchema.safeParse(
    jsonOf(
      `{"name": "cy", "age": 3, "score": 2, "admin": false, "tags": [], "role": "guest", "manager": null, "home": {}}`,
    ),
  );
  assert(!fieldRes.success, "nested field error");
  if (!fieldRes.success) {
    const flat = fieldRes.error.flatten();
    assert(flat.formErrors.length === 0, "no formErrors");
    const homeErrs = flat.fieldErrors["home"];
    assert(
      homeErrs !== undefined && homeErrs.length === 1 && homeErrs[0] === "Required",
      "home fieldErrors",
    );
  }

  // Multiple issues mixed between root and fields
  let issues: ZodIssue[] = [
    { code: "custom", path: [], message: "invalid payload" },
    { code: "too_small", path: ["name"], message: "too short" },
    { code: "invalid_type", path: ["name"], message: "must be string" },
    { code: "too_big", path: ["tags", 0], message: "tag too long" },
  ];
  const err = new ZodError(issues);
  const flat = err.flatten();
  assert(
    flat.formErrors.length === 1 && flat.formErrors[0] === "invalid payload",
    "formErrors",
  );
  const nameErrs = flat.fieldErrors["name"];
  assert(
    nameErrs !== undefined &&
      nameErrs.length === 2 &&
      nameErrs[0] === "too short" &&
      nameErrs[1] === "must be string",
    "name fieldErrors",
  );
  const tagErrs = flat.fieldErrors["tags"];
  assert(
    tagErrs !== undefined &&
      tagErrs.length === 1 &&
      tagErrs[0] === "tag too long",
    "tags fieldErrors",
  );
});

test("safeParseAsync resolves to SafeParseResult for valid and invalid Json", async () => {
  const schema = new ZodType<{ name: string & MinLength<1>; count: i64 }>();
  const ok = await schema.safeParseAsync(jsonOf(`{"name": "fish", "count": 7}`));
  assert(ok.success, "async valid");
  if (ok.success) {
    assert((ok.data.name as string) === "fish" && ok.data.count === 7, "async data");
  }

  const bad = await schema.safeParseAsync(jsonOf(`{"name": "", "count": 7}`));
  assert(!bad.success, "async invalid");
  if (!bad.success) {
    const issue: Ref<ZodIssue> = bad.error.issues[0]!;
    assert(issue.code === "too_small", `expected too_small, got ${issue.code}`);
    assert(issue.path.length === 1 && issue.path[0] === "name", "async path");
  }
});

test("lowerZod accepts inline safeParse and safeParseAsync calls", () => {
  const src = `import { z } from "zod";
async function run(raw: Json) {
  const a = z.string().min(1).safeParse(raw);
  const b = await z.object({ n: z.number().int() }).safeParseAsync(raw);
  return [a, b];
}
`;
  let ids: { last: usize } = { last: 0 };
  try {
    let stmts = parse(src, ids);
    lowerZod(ids, stmts);
  } catch (e) {
    assert(false, `lowerZod should accept safeParse/safeParseAsync: ${e.message}`);
  }
});

test("migrateRoutes gives Hono c.req.json() the Json type argument", () => {
  const src = `import { Hono } from "hono";
const app = new Hono();
app.post("/users", async (c) => {
  const body = await c.req.json();
  const typed = await c.req.json<User>();
  return c.json({ ok: true });
});
`;
  let ids: { last: usize } = { last: 0 };
  try {
    const program = parse(src, ids);
    const migrated = migrateRoutes(src, program);
    assert(
      migrated.text.includes("await req.json<Json>()"),
      `expected req.json<Json>(), got:\n${migrated.text}`,
    );
    assert(
      migrated.text.includes("await req.json<User>()"),
      `expected explicit type arg preserved, got:\n${migrated.text}`,
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("survey recognizes supported zod methods and names unsupported ones", () => {
  const supported = `import { z } from "zod";
const User = z.object({
  name: z.string().min(1).max(20),
  age: z.number().int().nonnegative(),
});
async function handle(raw: Json) {
  const a = User.safeParse(raw);
  if (!a.success) return a.error.flatten();
  const b = await z.string().safeParseAsync(raw);
  return b;
}
`;
  const missing = `import { z } from "zod";
const Contact = z.object({
  email: z.string().email(),
  createdAt: z.date(),
});
const PartialContact = Contact.partial();
const Transformed = z.string().transform((s) => s.trim());
`;
  try {
    const okFindings = findingsIn("ok.ts", supported).filter(
      (f) => f.rule === "zod",
    );
    assert(
      okFindings.length === 0,
      `expected no zod findings, got: ${okFindings.map((f) => f.message).join("; ")}`,
    );
    const badFindings = findingsIn("bad.ts", missing).filter(
      (f) => f.rule === "zod",
    );
    const msgs = badFindings.map((f) => f.message).join("\n");
    assert(msgs.includes("zod.email"), `expected zod.email in:\n${msgs}`);
    assert(msgs.includes("zod.date"), `expected zod.date in:\n${msgs}`);
    assert(msgs.includes("zod.partial"), `expected zod.partial in:\n${msgs}`);
    assert(msgs.includes("zod.transform"), `expected zod.transform in:\n${msgs}`);
  } catch (e) {
    assert(false, e.message);
  }
});
