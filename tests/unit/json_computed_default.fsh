// Computed `@json.default(<expr>)`: native execution with FISH_LEAKS=1, compile-time checks,
// and OpenAPI schema generation.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { openapiOf } from "../../src/openapi.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-default-${name}-`));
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
    dir = mkdtempSync(join(tmpdir(), `fish-json-default-${name}-`));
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
  "computed @json.default runs fresh on missing fields, skips when present, and has zero leaks",
  () => {
    runs(
      "computed",
      `const calls = new Atomic(0);
function nextId(): i64 {
  return calls.add(1) + 1;
}

@derive(Json)
class Event {
  @json.default(nextId()) id: i64 = 0;
  @json.default(crypto.randomUUID()) uuid: string = "";
  @json.default(Date.now()) ts: i64 = 0;
  @json.default(42) count: i64 = 0;
  @json.default("ok") label: string = "";
  @json.default([]) tags: string[] = [];
  @json.default([nextId()]) nums: i64[] = [];
  name: string = "";
}

function main(): void throws JsonError {
  const a = JSON.parse<Event>(\`{"name":"first"}\`);
  const b = JSON.parse<Event>(\`{"name":"second"}\`);
  const callsAfterMissing = calls.load();
  const c = JSON.parse<Event>(\`{"id":99,"uuid":"given","ts":1234,"count":7,"label":"custom","tags":["x"],"nums":[8],"name":"third"}\`);
  const callsAfterPresent = calls.load();

  // Also test parse failure after a heap-allocated computed default was populated,
  // ensuring undo frees it with zero leaks under FISH_LEAKS=1.
  let failed = false;
  try {
    const _bad = JSON.parse<Event>(\`{}\`);
    console.log(_bad.name);
  } catch (_e) {
    failed = true;
  }

  console.log(a.id, b.id, a.nums[0], b.nums[0]);
  console.log(a.uuid.length === 36, b.uuid.length === 36, a.uuid !== b.uuid);
  console.log(a.ts > 0, b.ts > 0);
  console.log(a.count, a.label, a.tags.length);
  console.log(c.id, c.uuid, c.ts === 1234, c.count, c.label, c.tags[0], c.nums[0]);
  console.log(callsAfterMissing, callsAfterPresent, failed);
}
`,
      `1 3 2 4
true true true
true true
42 ok 0
99 given true 7 custom x 8
4 4 true
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "computed @json.default rejects type mismatches and throwing expressions",
  () => {
    refuses(
      "mismatch",
      `@derive(Json)
class Bad {
  @json.default(crypto.randomUUID()) n: i64 = 0;
}
function main() {
  console.log(JSON.stringify(new Bad()));
}
`,
      "i64",
    );
    refuses(
      "throws",
      `function boom(): i64 throws Error {
  throw new Error("boom");
}
@derive(Json)
class BadThrows {
  @json.default(boom()) n: i64 = 0;
}
function main() {
  console.log(JSON.stringify(new BadThrows()));
}
`,
      "throws",
    );
  },
  { timeout: 120_000 },
);

test(
  "OpenAPI marks computed @json.default fields optional with no default shown",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-default-openapi-"));
      const file = join(dir, "main.fsh");
      const src = `@derive(Json)
class Entry {
  @json.default(crypto.randomUUID()) id: string = "";
  @json.default(Date.now()) createdAt: i64 = 0;
  @json.default(1) version: i64 = 0;
  title: string = "";
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/entries", async (_req, body: Entry): Promise<Entry> => body);
  const res = await app.handle(new Request("http://h/entries"));
  console.log(res.status);
}
`;
      writeFileSync(file, src);
      const made = analyze(cachedSession(), src, file);
      const doc = openapiOf(made.checked.tables, "test", "1.0.0");
      assert(
        doc.document.includes(
          `"Entry":{"type":"object","properties":{"createdAt":{"type":"integer"},"id":{"type":"string"},"title":{"type":"string"},"version":{"type":"integer"}},"required":["title"]}`,
        ),
        `unexpected Entry schema in OpenAPI: ${doc.document}`,
      );
      assert(
        !doc.document.includes(`"default":`),
        `computed @json.default should not emit a default key: ${doc.document}`,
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
  { timeout: 120_000 },
);
