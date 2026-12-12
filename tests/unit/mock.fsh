// `fishc mock`: the check of a document in process, and the command run as the native fishc in the
// background, its answers read with fetch. A Fish child's output comes whole once it ends, so the
// command's stderr is written to a file and read as it grows. Each test kills what it started
// before it checks anything.
import { spawnSync, spawn, type ChildProcess } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { unservable } from "../../src/mock.fsh";
import { fishc, fishcPath, removed, same, scratch } from "./support.fsh";

test("a document the mock server can't answer from is refused with why", () => {
  same(
    unservable(`{"paths":{}}`) ?? "served",
    "served",
    "a document with no routes",
  );
  same(unservable(`[1]`) ?? "", "it isn't a JSON object", "an array");
  same(
    unservable(`{"openapi":"3.1.0"}`) ?? "",
    "it has no 'paths'",
    "no paths",
  );
  same(
    unservable(`{"paths":[]}`) ?? "",
    "its 'paths' isn't an object",
    "paths as an array",
  );
  assert((unservable("{") ?? "").startsWith("it isn't JSON: "), "not JSON");
});

const SPEC = `{"openapi":"3.1.0","info":{"title":"t","version":"1.0.0"},"paths":{
"/users/{id}":{"get":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"integer"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}},
"/users":{"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"object","properties":{"name":{"type":"string","minLength":2}},"required":["name"]}}}},"responses":{"201":{"description":"Created","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}},
"get":{"parameters":[{"name":"limit","in":"query","required":true,"schema":{"type":"integer"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"$ref":"#/components/schemas/User"}}}}}}}}},
"components":{"schemas":{"User":{"type":"object","properties":{"id":{"type":"integer","minimum":1,"maximum":9},"name":{"type":"string"},"role":{"enum":["admin","user"]},"boss":{"anyOf":[{"$ref":"#/components/schemas/User"},{"type":"null"}]}},"required":["id","name"]}}}}
`;

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function readOr(path: string): string {
  try {
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  } catch (_e) {
    return "";
  }
}

// The port in the server's line on `err`, or 0 when it never says it is listening.
async function listening(err: string): Promise<i64> {
  const deadline = performance.now() + 300000;
  const said = "mock server on http://127.0.0.1:";
  while (performance.now() < deadline) {
    const seen = readOr(err);
    const at = seen.indexOf(said);
    if (at >= 0 && seen.indexOf("\n", at) > at)
      return (
        parseInt(
          seen.slice(at + (said.length as i64), seen.indexOf("\n", at)),
        ) ?? 0
      );
    await sleep(100);
  }
  return 0;
}

// Each request as `<status> <body>`, a 405's `allow` header after it, one per line, or why a
// request failed.
async function answers(port: i64): Promise<string> {
  try {
    return await asked(`http://127.0.0.1:${port}`);
  } catch (e) {
    return `a request failed: ${e.message}`;
  }
}

async function asked(
  base: string,
): Promise<string> throws IoError | TypeError | JsonError | AbortError {
  let out: string[] = [];
  const requests: [string, string, string | undefined][] = [
    ["GET", "/users/5", undefined],
    ["GET", "/users/5", undefined],
    ["GET", "/users/abc", undefined],
    ["GET", "/users", undefined],
    ["POST", "/users", `{"name":"x"}`],
    ["POST", "/users", "nope"],
    ["PUT", "/users", undefined],
    ["GET", "/nowhere", undefined],
  ];
  for (const [method, path, body] of requests) {
    let res: Response;
    if (body === undefined) res = await fetch(base + path, { method });
    else res = await fetch(base + path, { method, body });
    const allow = res.headers.get("allow");
    const text = await res.text();
    out.push(
      `${res.status} ${text.trimEnd()}${allow === null ? "" : ` [allow: ${allow}]`}`,
    );
  }
  const made = await fetch(base + "/users", {
    method: "POST",
    body: `{"name":"xy"}`,
  });
  const madeText = await made.text();
  const user = JSON.parse<{ id: i64; name: string; role?: string }>(madeText);
  out.push(
    `${made.status} ${user.id >= 1 && user.id <= 9} ${user.name.startsWith("string-")}`,
  );
  return out.join("\n");
}

test(
  "fishc mock validates requests against a document and answers the same request the same way",
  async () => {
    const root = scratch("fish-mock-");
    write(join(root, "spec.json"), SPEC);
    const err = join(root, "mock.err");
    write(err, "");
    let child: ChildProcess | null = null;
    try {
      child = spawn(
        "sh",
        [
          "-c",
          `exec "$0" mock spec.json --port 0 --seed 7 2> ${JSON.stringify(err)}`,
          fishcPath(),
        ],
        { cwd: root, stdio: "ignore" },
      );
    } catch (e) {
      assert(false, `can't run fishc: ${e.message}`);
    }
    const port = await listening(err);
    let got = `never listened:\n${readOr(err)}`;
    if (port !== 0) got = await answers(port);
    if (child !== null) child!.kill("SIGTERM");
    spawnSync("pkill", ["-9", "-f", root]);
    const lines = got.split("\n");
    assert(
      lines.length === 9 &&
        lines[0]!.startsWith(`200 {"id":`) &&
        lines[1]! === lines[0]!,
      `the user twice:\n${got}`,
    );
    same(
      lines.slice(2).join("\n"),
      [
        `400 path parameter 'id': expected integer, got "abc"`,
        "400 the query parameter 'limit' is required",
        "400 body.name: expected at least 2 characters",
        "400 the request body isn't JSON",
        "405 PUT isn't one of POST, GET for /users [allow: POST, GET]",
        "404 no route in the document matches GET /nowhere",
        "201 true true",
      ].join("\n"),
      "the answers",
    );
    removed(root);
  },
  { timeout: 600_000 },
);

test(
  "fishc mock refuses a file that isn't a document, and flags it doesn't take",
  () => {
    const root = scratch("fish-mock-");
    write(join(root, "spec.json"), `{"openapi":"3.1.0"}`);
    const bad = fishc(root, ["mock", "spec.json"]);
    assert(
      bad.code === 1 &&
        bad.err.includes(
          "fishc mock: 'spec.json' isn't an OpenAPI document: it has no 'paths'",
        ),
      `exited with ${bad.code}: ${bad.err}`,
    );
    const port = fishc(root, ["mock", "spec.json", "--port", "70000"]);
    assert(
      port.code === 2 &&
        port.err.includes("fishc mock: '--port 70000' isn't a port"),
      `--port 70000 exited with ${port.code}: ${port.err}`,
    );
    const usage = fishc(root, ["mock", "spec.json", "--release"]);
    assert(
      usage.code === 2 &&
        usage.err.includes(
          "usage: fishc mock <file.fsh|spec.json> [--port <n>] [--seed <n>]",
        ),
      `--release exited with ${usage.code}: ${usage.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);
