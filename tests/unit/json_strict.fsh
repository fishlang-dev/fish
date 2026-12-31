// `@json.strict`: refuse unexpected fields in JSON.parse<T>, typed HTTP route bodies (JSON and
// forms), OpenAPI 3.1, JSON Schema 2020-12, and JS target.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { jsonSchemaOf, openapiOf } from "../../src/openapi.fsh";
import type { Type } from "../../src/typing.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-strict-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function refuses(name: string, src: string, snippet: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-strict-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    let message = "";
    try {
      analyze(cachedSession(), src, program);
    } catch (e) {
      message = e.message;
    }
    assert(
      message.includes(snippet),
      `${name}: expected error containing '${snippet}', got '${message}'`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

test(
  "@json.strict on types, interfaces, classes, and nested objects refuses unexpected fields with near match and zero leaks",
  () => {
    runs(
      "parse",
      `@json.strict
type User = {
  name: string;
  email: string;
  bio?: string;
};

// Same shape without @json.strict must still ignore extra fields.
type LooseUser = {
  name: string;
  email: string;
  bio?: string;
};

@json.strict
interface StrictAddr {
  city: string;
  zip: string;
}

type Envelope = {
  label: string;
  address: StrictAddr;
};

@json.strict
@derive(Json)
class Item {
  @json.rename("item_name") name: string = "";
  tags: string[] = [];
  price: i64 = 0;
}

@derive(Json)
@json.strict
class ReversedOrder {
  title: string = "";
}

function errOf<T>(input: string): string {
  try {
    const _v = JSON.parse<T>(input);
    return "OK";
  } catch (e) {
    if (e instanceof JsonError) return e.message;
    return "OTHER";
  }
}

function main(): void throws JsonError {
  // 1. Exact fields and missing optional field parse cleanly.
  const u1 = JSON.parse<User>(\`{"name":"Alice","email":"a@b.com"}\`);
  const u2 = JSON.parse<User>(\`{"name":"Bob","email":"b@b.com","bio":"hi"}\`);
  console.log(u1.name, u1.email, u1.bio === undefined, u2.bio ?? "");

  // 2. Non-strict type with identical shape ignores extra fields.
  const loose = JSON.parse<LooseUser>(\`{"name":"Carol","email":"c@b.com","extra":123}\`);
  console.log(loose.name, loose.email);

  // 3. Unexpected field with near match (after heap-allocated prior field) fails and frees cleanly.
  console.log(errOf<User>(\`{"name":"Alice","emial":"a@b.com"}\`));

  // 4. Unexpected field with no near match names the field without suggesting.
  console.log(errOf<User>(\`{"name":"Alice","email":"a@b.com","bogus":1}\`));

  // 5. Nested @json.strict object reports path and near match, freeing outer heap fields.
  console.log(errOf<Envelope>(\`{"label":"home","address":{"city":"NYC","zpi":"10001"}}\`));

  // 6. @json.strict @derive(Json) class with @json.rename suggests JSON key and frees heap tags.
  const okItem = JSON.parse<Item>(\`{"item_name":"book","tags":["a","b"],"price":10}\`);
  console.log(okItem.name, okItem.tags.length, okItem.price);
  console.log(errOf<Item>(\`{"tags":["a","b"],"item_nmae":"book","price":10}\`));

  // 7. Reversed decorator order (@derive(Json) before @json.strict).
  const okRev = JSON.parse<ReversedOrder>(\`{"title":"hello"}\`);
  console.log(okRev.title);
  console.log(errOf<ReversedOrder>(\`{"titl":"hello"}\`));
}
`,
      `Alice a@b.com true hi
Carol c@b.com
unexpected field 'emial' at $; did you mean 'email'?
unexpected field 'bogus' at $
unexpected field 'zpi' at $.address; did you mean 'zip'?
book 2 10
unexpected field 'item_nmae' at $; did you mean 'item_name'?
hello
unexpected field 'titl' at $; did you mean 'title'?
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "typed HTTP route with @json.strict body refuses unexpected fields for JSON and forms alike",
  () => {
    runs(
      "routes",
      `@json.strict
type StrictSignup = {
  name: string;
  email: string;
};

type LooseSignup = {
  name: string;
  email: string;
};

async function send(
  app: Ref<Router>,
  path: string,
  body: string,
  contentType: string,
): Promise<string> {
  let headers = new Headers();
  headers.set("content-type", contentType);
  const res = await app.handle(
    new Request("http://h" + path, { method: "POST", body, headers }),
  );
  const text = await res.text();
  return String(res.status) + "|" + text;
}

async function main(): Promise<void> {
  let app = new Router();
  app.post("/strict", async (_req, body: StrictSignup): Promise<StrictSignup> => body);
  app.post("/loose", async (_req, body: LooseSignup): Promise<LooseSignup> => body);

  // Strict JSON: exact accepted, typo rejected with near match.
  console.log(await send(app, "/strict", '{"name":"Ada","email":"ada@ex.com"}', "application/json"));
  console.log(await send(app, "/strict", '{"name":"Ada","emial":"ada@ex.com"}', "application/json"));

  // Strict form-urlencoded: exact accepted, typo rejected with near match, bogus rejected without suggestion.
  console.log(await send(app, "/strict", "name=Ada&email=ada%40ex.com", "application/x-www-form-urlencoded"));
  console.log(await send(app, "/strict", "name=Ada&emial=ada%40ex.com", "application/x-www-form-urlencoded"));
  console.log(await send(app, "/strict", "name=Ada&email=ada%40ex.com&bogus=1", "application/x-www-form-urlencoded"));

  // Strict multipart form: unexpected field rejected.
  let form = new FormData();
  form.append("name", "Ada");
  form.append("emial", "ada@ex.com");
  const mres = await app.handle(new Request("http://h/strict", { method: "POST", body: form }));
  const mtext = await mres.text();
  console.log(String(mres.status) + "|" + mtext);

  // Non-strict route still ignores extra fields in both JSON and forms.
  console.log(await send(app, "/loose", '{"name":"Ada","email":"ada@ex.com","extra":1}', "application/json"));
  console.log(await send(app, "/loose", "name=Ada&email=ada%40ex.com&extra=1", "application/x-www-form-urlencoded"));
}
`,
      `200|{"name":"Ada","email":"ada@ex.com"}
400|unexpected field 'emial' at $; did you mean 'email'?
200|{"name":"Ada","email":"ada@ex.com"}
400|unexpected field 'emial' at $; did you mean 'email'?
400|unexpected field 'bogus' at $
400|unexpected field 'emial' at $; did you mean 'email'?
200|{"name":"Ada","email":"ada@ex.com"}
200|{"name":"Ada","email":"ada@ex.com"}
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "OpenAPI and JSON Schema emit additionalProperties: false for @json.strict and omit it for non-strict types",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-strict-schema-"));
      const src = `@json.strict
type StrictBody = {
  name: string;
  email?: string;
};

type LooseBody = {
  name: string;
  email?: string;
};

@json.strict
@derive(Json)
class StrictClass {
  id: i64 = 0;
}

@derive(Json)
class LooseClass {
  id: i64 = 0;
}

async function main(): Promise<void> {
  let app = new Router();
  app.post("/strict-type", async (_req, body: StrictBody): Promise<StrictBody> => body);
  app.post("/loose-type", async (_req, body: LooseBody): Promise<LooseBody> => body);
  app.post("/strict-class", async (_req, body: StrictClass): Promise<StrictClass> => body);
  app.post("/loose-class", async (_req, body: LooseClass): Promise<LooseClass> => body);
  const res = await app.handle(new Request("http://h/strict-type"));
  console.log(res.status);
}
`;
      const file = join(dir, "main.fsh");
      writeFileSync(file, src);
      const made = analyze(cachedSession(), src, file);
      const doc = openapiOf(made.checked.tables, "api", "1.0.0").document;

      assert(
        doc.includes(
          `"StrictClass":{"type":"object","properties":{"id":{"type":"integer"}},"required":["id"],"additionalProperties":false}`,
        ),
        `expected additionalProperties:false on StrictClass in OpenAPI: ${doc}`,
      );
      assert(
        doc.includes(
          `"LooseClass":{"type":"object","properties":{"id":{"type":"integer"}},"required":["id"]}`,
        ),
        `expected no additionalProperties on LooseClass in OpenAPI: ${doc}`,
      );

      let strictBodyType: Type | undefined = undefined;
      let looseBodyType: Type | undefined = undefined;
      for (const r of made.checked.tables.routes.values()) {
        if (r.path === "/strict-type" && r.body !== undefined)
          strictBodyType = r.body;
        if (r.path === "/loose-type" && r.body !== undefined)
          looseBodyType = r.body;
      }
      assert(strictBodyType !== undefined, "found StrictBody type");
      assert(looseBodyType !== undefined, "found LooseBody type");

      same(
        jsonSchemaOf(made.checked.tables.typing, strictBodyType!),
        `{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"email":{"type":"string"},"name":{"type":"string"}},"required":["name"],"additionalProperties":false}`,
        "standalone JSON Schema for StrictBody",
      );
      same(
        jsonSchemaOf(made.checked.tables.typing, looseBodyType!),
        `{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"email":{"type":"string"},"name":{"type":"string"}},"required":["name"]}`,
        "standalone JSON Schema for LooseBody",
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 60_000 },
);

test(
  "@json.strict compile-time validation refuses invalid targets and arguments",
  () => {
    refuses(
      "class-no-derive",
      `@json.strict
class Plain {
  x: i64 = 0;
}
function main() {}
`,
      "@derive(Json)",
    );
    refuses(
      "with-args",
      `@json.strict(true)
type A = { x: i64 };
function main() {}
`,
      "takes no arguments",
    );
    refuses(
      "non-object",
      `@json.strict
type N = i64;
function main() {
  const _x: N = 1;
}
`,
      "requires an object type",
    );
  },
  { timeout: 60_000 },
);

test(
  "JS target refuses unexpected fields with near match on @json.strict types and classes",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-strict-js-"));
      const src = `@json.strict
type User = {
  name: string;
  email: string;
};

type LooseUser = {
  name: string;
  email: string;
};

@json.strict
@derive(Json)
class Item {
  title: string = "";
}

function errOf<T>(input: string): string {
  try {
    const _v = JSON.parse<T>(input);
    return "OK";
  } catch (e) {
    if (e instanceof JsonError) return e.message;
    return "OTHER";
  }
}

function main(): void throws JsonError {
  const u = JSON.parse<User>(\`{"name":"Ada","email":"a@b.com"}\`);
  const l = JSON.parse<LooseUser>(\`{"name":"Ada","email":"a@b.com","extra":1}\`);
  console.log(u.name, l.name);
  console.log(errOf<User>(\`{"name":"Ada","emial":"a@b.com"}\`));
  console.log(errOf<User>(\`{"name":"Ada","email":"a@b.com","bogus":1}\`));
  console.log(errOf<Item>(\`{"titl":"book"}\`));
}
`;
      const file = join(dir, "main.fsh");
      writeFileSync(file, src);
      const made = analyze(cachedSession(), src, file);
      const js = jsModule(made.checked, {
        src,
        file,
        sources: [],
        release: false,
        library: false,
      }).js;
      const out = join(dir, "main.mjs");
      writeFileSync(out, js);
      const ran = spawnSync("node", [out]);
      same(text(ran.stderr), "", "JS stderr");
      assert(
        ran.status === 0,
        `node exited with status ${ran.status ?? -1}`,
      );
      same(
        text(ran.stdout),
        `Ada Ada
unexpected field 'emial' at $; did you mean 'email'?
unexpected field 'bogus' at $
unexpected field 'titl' at $; did you mean 'title'?
`,
        "JS stdout",
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 60_000 },
);
