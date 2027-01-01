// `fishc openapi diff`: breaking and non-breaking changes between two OpenAPI documents,
// or between a Fish program's routes and a committed `api.json`.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  diffOpenapi,
  formatOpenapiDiff,
  openapiDiffJson,
  type DiffChange,
} from "../../src/breaking.fsh";
import { runOpenapiDiff } from "../../src/main.fsh";
import { removed, same, scratch } from "./support.fsh";

const BASE_DOC = `{"openapi":"3.1.0","info":{"title":"api","version":"1.0.0"},"paths":{"/users":{"get":{"parameters":[{"name":"limit","in":"query","required":false,"schema":{"type":"integer"}},{"name":"x-trace","in":"header","required":false,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"$ref":"#/components/schemas/User"}}}}}}},"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"$ref":"#/components/schemas/CreateUser"}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}},"/users/{id}":{"delete":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"204":{"description":"No Content"}}}}},"components":{"schemas":{"CreateUser":{"type":"object","properties":{"age":{"type":"number"},"bio":{"type":"string"},"name":{"type":"string"},"role":{"enum":["admin","user"]}},"required":["name"]},"User":{"type":"object","properties":{"email":{"type":"string"},"id":{"type":"integer"},"name":{"type":"string"},"status":{"enum":["active","disabled"]}},"required":["email","id","name","status"]}}}}`;

function summarize(changes: Ref<DiffChange[]>): string {
  let out: string[] = [];
  for (const c of changes)
    out.push(
      `[${c.category}] ${c.route} ${c.location}: ${c.before} -> ${c.after}`,
    );
  return out.join("\n");
}

function project(files: Ref<[string, string][]>): string {
  const dir = scratch("fish-openapi-diff-");
  try {
    for (const [name, text] of files) writeFileSync(join(dir, name), text);
  } catch (e) {
    assert(false, `can't write fixture: ${e.message}`);
  }
  return dir;
}

test("identical OpenAPI documents report zero breaking and zero non-breaking changes", () => {
  try {
    const diff = diffOpenapi(BASE_DOC, BASE_DOC);
    same(`${diff.breaking.length}`, "0", "breaking count");
    same(`${diff.nonBreaking.length}`, "0", "non-breaking count");
    same(
      formatOpenapiDiff(diff, "old.json", "new.json"),
      "no changes between old.json and new.json",
      "human output",
    );
    const parsed = JSON.parse(openapiDiffJson(diff));
    same(
      JSON.stringify(parsed),
      `{"breakingCount":0,"nonBreakingCount":0,"breaking":[],"nonBreaking":[]}`,
      "json output",
    );
  } catch (e) {
    assert(false, `diff failed: ${e.message}`);
  }
});

test("non-breaking additions and compatible widenings/narrowings produce zero breaking changes", () => {
  const after = BASE_DOC.replace(
    `"/users/{id}":{"delete":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"204":{"description":"No Content"}}}}`,
    `"/users/{id}":{"delete":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"204":{"description":"No Content"}}}},"/health":{"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"boolean"}}}}}}}`,
  )
    .replace(
      `"bio":{"type":"string"},"name":{"type":"string"},"role":{"enum":["admin","user"]}`,
      `"bio":{"type":"string"},"name":{"type":"string"},"nickname":{"type":"string"},"role":{"enum":["admin","user","guest"]}`,
    )
    .replace(
      `"status":{"enum":["active","disabled"]}},"required":["email","id","name","status"]`,
      `"createdAt":{"type":"string"},"status":{"enum":["active"]}},"required":["email","id","name","status"]`,
    );
  try {
    const diff = diffOpenapi(BASE_DOC, after);
    same(summarize(diff.breaking), "", "zero breaking changes");
    const nonBreaking = summarize(diff.nonBreaking);
    assert(
      nonBreaking.includes("[added-route] GET /health route: none -> present"),
      `expected added route:\n${nonBreaking}`,
    );
    assert(
      nonBreaking.includes(
        `[widened-request] POST /users body.role: "admin" | "user" -> "admin" | "user" | "guest"`,
      ),
      `expected widened request enum:\n${nonBreaking}`,
    );
    assert(
      nonBreaking.includes(
        "[widened-request] POST /users body.nickname: none -> optional",
      ),
      `expected added optional request field:\n${nonBreaking}`,
    );
    assert(
      nonBreaking.includes(
        "[narrowed-response] GET /users response 200[].createdAt: none -> optional",
      ),
      `expected added response field:\n${nonBreaking}`,
    );
    assert(
      nonBreaking.includes(
        `[narrowed-response] POST /users response 200.status: "active" | "disabled" -> "active"`,
      ),
      `expected narrowed response enum:\n${nonBreaking}`,
    );
  } catch (e) {
    assert(false, `diff failed: ${e.message}`);
  }
});

test("detects removed routes, narrowed request params/fields/unions, and widened responses", () => {
  const after = `{"openapi":"3.1.0","info":{"title":"api","version":"2.0.0"},"paths":{"/users":{"get":{"parameters":[{"name":"limit","in":"query","required":true,"schema":{"type":"integer"}},{"name":"tenant","in":"header","required":true,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"$ref":"#/components/schemas/User"}}}}},"206":{"description":"Partial"}}},"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"$ref":"#/components/schemas/CreateUser"}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}}},"components":{"schemas":{"CreateUser":{"type":"object","properties":{"age":{"type":"integer"},"email":{"type":"string"},"name":{"type":"string"},"role":{"enum":["admin"]}},"required":["email","name"]},"User":{"type":"object","properties":{"id":{"type":"number"},"name":{"anyOf":[{"type":"string"},{"type":"null"}]},"status":{"enum":["active","disabled","pending"]}},"required":["id","status"]}}}}`;
  try {
    const diff = diffOpenapi(BASE_DOC, after);
    const report = summarize(diff.breaking);
    assert(
      report.includes(
        "[removed-route] DELETE /users/{id} route: present -> removed",
      ),
      `missing removed route:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] GET /users param query.limit: optional -> required",
      ),
      `missing param became required:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] GET /users param header.x-trace: optional -> removed",
      ),
      `missing removed optional param:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] GET /users param header.tenant: none -> required",
      ),
      `missing new required param:\n${report}`,
    );
    assert(
      report.includes(
        "[widened-response] GET /users response 206: none -> 206",
      ),
      `missing new response status:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] POST /users body.age: number -> integer",
      ),
      `missing primitive narrowing:\n${report}`,
    );
    assert(
      report.includes(
        `[narrowed-request] POST /users body.role: "admin" | "user" -> "admin"`,
      ),
      `missing request enum narrowing:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] POST /users body.email: none -> required",
      ),
      `missing new required request field:\n${report}`,
    );
    assert(
      report.includes(
        "[narrowed-request] POST /users body.bio: optional -> removed",
      ),
      `missing removed optional request field:\n${report}`,
    );
    assert(
      report.includes(
        "[widened-response] POST /users response 200.email: required -> removed",
      ),
      `missing removed required response field:\n${report}`,
    );
    assert(
      report.includes(
        "[widened-response] POST /users response 200.name: required -> optional",
      ),
      `missing required response field becoming optional:\n${report}`,
    );
    assert(
      report.includes(
        "[widened-response] POST /users response 200.name: string -> string | null",
      ),
      `missing response nullable widening:\n${report}`,
    );
    assert(
      report.includes(
        "[widened-response] POST /users response 200.id: integer -> number",
      ),
      `missing response primitive widening:\n${report}`,
    );
    assert(
      report.includes(
        `[widened-response] POST /users response 200.status: "active" | "disabled" -> "active" | "disabled" | "pending"`,
      ),
      `missing response enum widening:\n${report}`,
    );
  } catch (e) {
    assert(false, `diff failed: ${e.message}`);
  }
});

test("detects optional request body becoming required", () => {
  const before = `{"openapi":"3.1.0","info":{"title":"t","version":"1"},"paths":{"/items":{"post":{"requestBody":{"required":false,"content":{"application/json":{"schema":{"type":"object","properties":{"name":{"type":"string"}}}}}},"responses":{"200":{"description":"OK"}}}}}}`;
  const after = before.replace(`"required":false`, `"required":true`);
  try {
    const diff = diffOpenapi(before, after);
    same(
      summarize(diff.breaking),
      "[narrowed-request] POST /items body: optional -> required",
      "optional body became required",
    );
  } catch (e) {
    assert(false, `diff failed: ${e.message}`);
  }
});

test("resolves cyclic and mutually recursive $ref schemas safely without looping", () => {
  const cyclicBefore = `{"openapi":"3.1.0","info":{"title":"t","version":"1"},"paths":{"/tree":{"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/Node"}}}}}}}},"components":{"schemas":{"Node":{"type":"object","properties":{"value":{"type":"string"},"child":{"$ref":"#/components/schemas/Branch"},"next":{"anyOf":[{"$ref":"#/components/schemas/Node"},{"type":"null"}]}},"required":["value"]},"Branch":{"type":"object","properties":{"parent":{"$ref":"#/components/schemas/Node"}},"required":["parent"]}}}}`;
  const cyclicAfter = cyclicBefore.replace(
    `"value":{"type":"string"}`,
    `"value":{"anyOf":[{"type":"string"},{"type":"null"}]}`,
  );
  try {
    const sameDiff = diffOpenapi(cyclicBefore, cyclicBefore);
    same(`${sameDiff.breaking.length}`, "0", "identical cyclic schemas");
    const changed = diffOpenapi(cyclicBefore, cyclicAfter);
    same(
      summarize(changed.breaking),
      "[widened-response] GET /tree response 200.value: string -> string | null",
      "widened field inside cyclic schema",
    );
  } catch (e) {
    assert(false, `cyclic diff failed: ${e.message}`);
  }
});

const SERVICE_V1 = `type CreateItem = { name: string; tag?: string };
type Item = { id: i64; name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/items", async (_req, body: CreateItem): Promise<Item> => ({ id: 1, name: body.name }));
  app.get("/items", async (_req): Promise<Item[]> => []);
  const res = await app.handle(new Request("http://h/items"));
  console.log(res.status);
}
`;

const COMMITTED_API = `{"openapi":"3.1.0","info":{"title":"main.fsh","version":"0.0.0"},"paths":{"/items":{"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"object","properties":{"name":{"type":"string"},"tag":{"type":"string"}},"required":["name"]}},"application/x-www-form-urlencoded":{"schema":{"type":"object","properties":{"name":{"type":"string"},"tag":{"type":"string"}},"required":["name"]}},"multipart/form-data":{"schema":{"type":"object","properties":{"name":{"type":"string"},"tag":{"type":"string"}},"required":["name"]}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"integer"},"name":{"type":"string"}},"required":["id","name"]}}}},"400":{"description":"Bad Request","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}},"415":{"description":"Unsupported Media Type","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}}}},"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"type":"object","properties":{"id":{"type":"integer"},"name":{"type":"string"}},"required":["id","name"]}}}}}}}}},"components":{"schemas":{"ProblemDetails":{"type":"object","properties":{"detail":{"type":"string"},"errors":{"type":"array","items":{"$ref":"#/components/schemas/ValidationIssue"}},"status":{"type":"integer"},"title":{"type":"string"},"truncated":{"type":"boolean"},"type":{"type":"string"}},"required":["detail","status","title","type"]},"ValidationIssue":{"type":"object","properties":{"expected":{"type":"string"},"message":{"type":"string"},"path":{"type":"string"}},"required":["expected","message","path"]}}}}`;

test(
  "runOpenapiDiff compares two JSON files and a Fish program against a committed api.json",
  () => {
    const dir = project([
      ["api.json", COMMITTED_API],
      ["main.fsh", SERVICE_V1],
    ]);
    const apiPath = join(dir, "api.json");
    const progPath = join(dir, "main.fsh");

    const okJson = runOpenapiDiff(apiPath, apiPath, false);
    same(`${okJson.code}`, "0", "two identical json files exit 0");

    const okProg = runOpenapiDiff(apiPath, progPath, false);
    same(`${okProg.code}`, "0", "matching program vs api.json exits 0");

    const okReverse = runOpenapiDiff(progPath, apiPath, true);
    same(`${okReverse.code}`, "0", "program as old vs api.json as new exits 0");
    assert(
      okReverse.out.includes(`"breakingCount":0`),
      `expected json breakingCount 0:\n${okReverse.out}`,
    );

    // Mutate program: remove GET /items, add required request field `sku`, remove response field `name`.
    const brokenSrc = `type CreateItem = { name: string; sku: string; tag?: string };
type Item = { id: i64 };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/items", async (_req, body: CreateItem): Promise<Item> => ({ id: body.sku.length as i64 }));
  const res = await app.handle(new Request("http://h/items"));
  console.log(res.status);
}
`;
    try {
      writeFileSync(progPath, brokenSrc);
    } catch (e) {
      assert(false, `can't update program: ${e.message}`);
    }

    const broke = runOpenapiDiff(apiPath, progPath, false);
    same(`${broke.code}`, "1", "breaking program changes exit 1");
    assert(
      broke.out.includes("GET /items") &&
        broke.out.includes("body.sku") &&
        broke.out.includes("response 200.name"),
      `expected breaking details:\n${broke.out}`,
    );

    const brokeJson = runOpenapiDiff(apiPath, progPath, true);
    same(`${brokeJson.code}`, "1", "--json exits 1 on breaking changes");
    assert(
      brokeJson.out.includes(`"category":"removed-route"`) &&
        brokeJson.out.includes(`"category":"narrowed-request"`) &&
        brokeJson.out.includes(`"category":"widened-response"`),
      `expected json categories:\n${brokeJson.out}`,
    );

    removed(dir);
  },
  { timeout: 120_000 },
);
