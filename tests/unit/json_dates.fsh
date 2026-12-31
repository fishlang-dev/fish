// Dates in JSON: JSON.stringify, JSON.parse<T>, JsonError with field path and zero leaks,
// user-defined Date refusal, OpenAPI / JSON Schema date-time format, and JS backend.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { jsModule } from "../../src/jsgen.fsh";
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
    dir = mkdtempSync(join(tmpdir(), `fish-json-dates-${name}-`));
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

function refuses(name: string, src: string, code: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-json-dates-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    let gotCode = "";
    try {
      analyze(cachedSession(), src, program);
    } catch (e) {
      if (e instanceof CompileError) gotCode = e.code;
      else gotCode = e.message;
    }
    same(gotCode, code, `${name} error code`);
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
  "JSON.stringify writes Date as ISO 8601 alone, in objects, arrays, tuples, maps, unions and @derive(Json) classes",
  () => {
    runs(
      "stringify",
      `@derive(Json)
class Event {
  title: string = "";
  at: Date = new Date(0);
  updated?: Date;
  deleted: Date | null = null;
}

function main(): void {
  const epoch = new Date(0);
  const sample = new Date("2026-01-02T03:04:05.678Z");
  const pre = new Date("1969-12-31T23:59:59.999Z");
  const wide = new Date("+010000-01-01T00:00:00.000Z");
  const neg = new Date("-000001-01-01T00:00:00.000Z");

  console.log(JSON.stringify(epoch));
  console.log(JSON.stringify(sample));
  console.log(JSON.stringify(pre));
  console.log(JSON.stringify(wide));
  console.log(JSON.stringify(neg));

  const obj: { at: Date; opt?: Date } = { at: new Date("2026-01-02T03:04:05.678Z") };
  console.log(JSON.stringify(obj));

  const arr: Date[] = [new Date(0), new Date("2026-01-02T03:04:05.678Z")];
  console.log(JSON.stringify(arr));

  const tup: [Date, string] = [new Date(0), "ok"];
  console.log(JSON.stringify(tup));

  let m = new Map<string, Date>();
  m.set("start", new Date(0));
  console.log(JSON.stringify(m));

  const maybe1: Date | null = new Date(0);
  const maybe2: Date | null = null;
  console.log(JSON.stringify(maybe1), JSON.stringify(maybe2));

  let ev = new Event();
  ev.title = "launch";
  ev.at = new Date("2026-01-02T03:04:05.678Z");
  ev.updated = new Date("2026-01-03T00:00:00.000Z");
  console.log(JSON.stringify(ev));
}
`,
      `"1970-01-01T00:00:00.000Z"
"2026-01-02T03:04:05.678Z"
"1969-12-31T23:59:59.999Z"
"+010000-01-01T00:00:00.000Z"
"-000001-01-01T00:00:00.000Z"
{"at":"2026-01-02T03:04:05.678Z"}
["1970-01-01T00:00:00.000Z","2026-01-02T03:04:05.678Z"]
["1970-01-01T00:00:00.000Z","ok"]
{"start":"1970-01-01T00:00:00.000Z"}
"1970-01-01T00:00:00.000Z" null
{"title":"launch","at":"2026-01-02T03:04:05.678Z","updated":"2026-01-03T00:00:00.000Z","deleted":null}
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "JSON.parse<T> parses ISO 8601 into Date alone, in objects, arrays, unions and @derive(Json) classes, and rejects invalid dates with JsonError naming the field",
  () => {
    runs(
      "parse",
      `@derive(Json)
class Event {
  name: string = "";
  tags: string[] = [];
  createdAt: Date = new Date(0);
  updatedAt?: Date;
  deletedAt: Date | null = null;
  @json.default(new Date(0)) fallbackAt: Date = new Date(0);
}

function failMsg<T>(input: string): string {
  try {
    const _v = JSON.parse<T>(input);
    return "OK";
  } catch (e) {
    if (e instanceof JsonError) return e.message;
    return "OTHER";
  }
}

function main(): void throws JsonError {
  const d1 = JSON.parse<Date>(\`"2026-01-02T03:04:05.678Z"\`);
  const d2 = JSON.parse<Date>(\`"2026-01-02"\`);
  const d3 = JSON.parse<Date>(\`"2026-01-02T05:04:05+02:00"\`);
  const d4 = JSON.parse<Date>(\`"+010000-01-01T00:00:00.000Z"\`);
  console.log(d1.toISOString(), d2.toISOString(), d3.toISOString(), d4.toISOString());

  const arr = JSON.parse<Date[]>(\`["1970-01-01T00:00:00.000Z","2026-01-02T03:04:05.678Z"]\`);
  console.log(arr.length, arr[0]!.getTime(), arr[1]!.toISOString());

  const u1 = JSON.parse<Date | null>(\`"2026-01-02T03:04:05.678Z"\`);
  const u2 = JSON.parse<Date | null>(\`null\`);
  console.log(u1 !== null ? u1.toISOString() : "null", u2 === null);

  const ds1 = JSON.parse<Date | string>(\`"2026-01-02T03:04:05.678Z"\`);
  const ds2 = JSON.parse<Date | string>(\`"plain-text"\`);
  console.log(ds1 instanceof Date, typeof ds2 === "string");

  const ev = JSON.parse<Event>(\`{"name":"deploy","tags":["a","b"],"createdAt":"2026-01-02T03:04:05.678Z","deletedAt":null}\`);
  console.log(ev.name, ev.createdAt.toISOString(), ev.updatedAt === undefined, ev.deletedAt === null, ev.fallbackAt.getTime());

  // Invalid date values in a field must throw JsonError naming the field and leak nothing.
  const e1 = failMsg<Event>(\`{"name":"x","tags":["leaked"],"createdAt":"not-a-date","deletedAt":null}\`);
  const e2 = failMsg<Event>(\`{"name":"x","tags":["leaked"],"createdAt":12345,"deletedAt":null}\`);
  const e3 = failMsg<Event>(\`{"name":"x","tags":["leaked"],"createdAt":"2026-02-30T00:00:00Z","deletedAt":null}\`);
  const e4 = failMsg<Event>(\`{"name":"x","tags":["leaked"],"createdAt":"Sun, 06 Nov 1994 08:49:37 GMT","deletedAt":null}\`);
  console.log(e1.includes("createdAt"), e2.includes("createdAt"), e3.includes("createdAt"), e4.includes("createdAt"));
}
`,
      `2026-01-02T03:04:05.678Z 2026-01-02T00:00:00.000Z 2026-01-02T03:04:05.000Z +010000-01-01T00:00:00.000Z
2 0 2026-01-02T03:04:05.678Z
2026-01-02T03:04:05.678Z true
true true
deploy 2026-01-02T03:04:05.678Z true true 0
true true true true
`,
    );
  },
  { timeout: 120_000 },
);

test(
  "a user-defined class named Date is not treated as std Date in JSON",
  () => {
    refuses(
      "user-date",
      `class Date {
  value: i64 = 0;
}
function main() {
  console.log(JSON.stringify(new Date()));
}
`,
      "E0509",
    );
  },
  { timeout: 60_000 },
);

test(
  "OpenAPI and JSON Schema emit string with format date-time for Date",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-dates-schema-"));
      const src = `@derive(Json)
class Event {
  at: Date = new Date(0);
  until?: Date;
  cleared: Date | null = null;
}

async function main(): Promise<void> {
  let app = new Router();
  app.post("/events", async (_req, body: Event): Promise<Date> => body.at);
  const res = await app.handle(new Request("http://h/events"));
  console.log(res.status);
}
`;
      const file = join(dir, "main.fsh");
      writeFileSync(file, src);
      const made = analyze(cachedSession(), src, file);
      const doc = openapiOf(made.checked.tables, "cal", "1.0.0").document;
      assert(
        doc.includes(`"at":{"type":"string","format":"date-time"}`),
        `expected date-time for Event.at in OpenAPI: ${doc}`,
      );
      assert(
        doc.includes(`"until":{"type":"string","format":"date-time"}`),
        `expected date-time for Event.until in OpenAPI: ${doc}`,
      );
      assert(
        doc.includes(
          `"cleared":{"anyOf":[{"type":"string","format":"date-time"},{"type":"null"}]}`,
        ),
        `expected nullable date-time for Event.cleared in OpenAPI: ${doc}`,
      );
      assert(
        doc.includes(
          `"200":{"description":"OK","content":{"application/json":{"schema":{"type":"string","format":"date-time"}}}}`,
        ),
        `expected date-time response schema in OpenAPI: ${doc}`,
      );
      assert(
        !doc.includes(`"#/components/schemas/Date"`),
        `Date should be inline date-time, not a component ref: ${doc}`,
      );

      // Also check standalone jsonSchemaOf on the response Date type.
      let dateType: Type | undefined = undefined;
      for (const r of made.checked.tables.routes.values()) {
        if (r.response !== undefined) dateType = r.response;
      }
      assert(dateType !== undefined, "found Date response type");
      same(
        jsonSchemaOf(made.checked.tables.typing, dateType!),
        `{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"string","format":"date-time"}`,
        "standalone JSON Schema for Date",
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
  "JS target stringifies valid and invalid Dates and parses ISO 8601 into Date",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-json-dates-js-"));
      const src = `type Event = {
  at: Date;
  deleted: Date | null;
};

function writeDate(d: Date): string {
  return JSON.stringify(d);
}

function main(): void throws JsonError {
  const parsed = JSON.parse<Event>(\`{"at":"2026-01-02T03:04:05.678Z","deleted":null}\`);
  console.log(JSON.stringify(parsed));
  console.log(writeDate(parsed.at));
  let bad = "";
  try {
    const _x = JSON.parse<Event>(\`{"at":"bogus","deleted":null}\`);
    bad = "OK";
  } catch (e) {
    if (e instanceof JsonError) bad = e.message;
  }
  console.log(bad.includes("at"));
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
      writeFileSync(
        out,
        js + "\nconsole.log(writeDate(new Date(NaN)));\n",
      );
      const ran = spawnSync("node", [out]);
      same(text(ran.stderr), "", "JS stderr");
      assert(
        ran.status === 0,
        `node exited with status ${ran.status ?? -1}`,
      );
      same(
        text(ran.stdout),
        `{"at":"2026-01-02T03:04:05.678Z","deleted":null}
"2026-01-02T03:04:05.678Z"
true
null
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
