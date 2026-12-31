// Tests for the hint when a JSON object body is sent to a typed route with
// Content-Type: application/x-www-form-urlencoded (as `curl -d '{...}'` labels it).
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-json-as-form-"));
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
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    const status = ran.status ?? -1;
    assert(status === 0, `${name} exit=${String(status)} stderr=${err}`);
    same(err.trim(), "", `${name} leaks/stderr`);
    stdout = text(ran.stdout).trim();
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir.length > 0) rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test(
  "typed route hints application/json when JSON object is sent as form-urlencoded",
  () => {
    const out = runCompiled(
      "json_as_form",
      `
type Person = { name: string; age: i64 };
type OptionalPatch = { name?: string; age?: i64 };

async function send(
  app: Ref<Router>,
  path: string,
  body: string,
  contentType: string,
): Promise<string> {
  let headers = new Headers();
  if (contentType.length > 0) headers.set("content-type", contentType);
  const res = await app.handle(
    new Request("http://h" + path, { method: "POST", body, headers }),
  );
  const text = await res.text();
  return String(res.status) + "|" + text;
}

async function main(): Promise<void> {
  let app = new Router();
  app.post("/people", async (_req, body: Person): Promise<Person> => body);
  app.post("/patch", async (_req, body: OptionalPatch): Promise<OptionalPatch> => body);

  // 1. JSON object sent with application/x-www-form-urlencoded (like curl -d '{"name":"alice","age":30}')
  console.log("1:" + await send(app, "/people", '{"name":"alice","age":30}', "application/x-www-form-urlencoded"));

  // 2. Leading whitespace + charset parameter + mixed-case content type
  console.log("2:" + await send(app, "/people", '  \\n\\t {"name":"alice","age":30}', "Application/X-WWW-Form-Urlencoded; charset=utf-8"));

  // 3. Pretty-printed JSON object with whitespace after opening brace
  console.log("3:" + await send(app, "/people", ' {\\n  "name": "alice"\\n}', "application/x-www-form-urlencoded"));

  // 4. Empty JSON object sent as form-urlencoded
  console.log("4:" + await send(app, "/people", "{}", "application/x-www-form-urlencoded"));

  // 5. Normal valid form body accepted unchanged
  console.log("5:" + await send(app, "/people", "name=alice&age=30", "application/x-www-form-urlencoded"));

  // 6. Normal invalid form body (missing required field, not JSON) keeps missing-field error
  console.log("6:" + await send(app, "/people", "wrong=1", "application/x-www-form-urlencoded"));

  // 7. Non-JSON brace-prefixed body keeps normal missing-field error
  console.log("7:" + await send(app, "/people", "{notjson=1", "application/x-www-form-urlencoded"));

  // 8. Normal form body with invalid field type keeps field-type error
  console.log("8:" + await send(app, "/people", "name=alice&age=nope", "application/x-www-form-urlencoded"));

  // 9. Normal JSON body with application/json accepted unchanged
  console.log("9:" + await send(app, "/people", '{"name":"alice","age":30}', "application/json"));

  // 10. All-optional body type: form parsing succeeds, so accepted unchanged
  console.log("10:" + await send(app, "/patch", '{"name":"alice"}', "application/x-www-form-urlencoded"));

  // 11. Multipart form missing a field keeps normal missing-field error
  let form = new FormData();
  form.append("age", "30");
  const multiRes = await app.handle(
    new Request("http://h/people", { method: "POST", body: form }),
  );
  const multiText = await multiRes.text();
  console.log("11:" + String(multiRes.status) + "|" + multiText);

  // 12. Streamed request body carrying JSON as form-urlencoded
  const stream = new ReadableStream<u8[]>({
    start(ctrl: ReadableStreamDefaultController<u8[]>) {
      ctrl.enqueue(new TextEncoder().encode('{"name":"alice","age":30}'));
      ctrl.close();
    },
  });
  let sh = new Headers();
  sh.set("content-type", "application/x-www-form-urlencoded");
  const streamRes = await app.handle(
    new Request("http://h/people", { method: "POST", body: stream, headers: sh }),
  );
  const streamText = await streamRes.text();
  console.log("12:" + String(streamRes.status) + "|" + streamText);
}
`,
    );
    const lines = out.split("\n");
    assert(lines.length === 12, `expected 12 lines, got:\n${out}`);
    const hint =
      "400|the body looks like JSON sent with Content-Type: application/x-www-form-urlencoded; send Content-Type: application/json instead";
    same(lines[0], "1:" + hint, "case 1: plain curl -d JSON");
    same(lines[1], "2:" + hint, "case 2: leading whitespace + charset + case");
    same(lines[2], "3:" + hint, "case 3: whitespace after brace");
    same(lines[3], "4:" + hint, "case 4: empty JSON object");
    same(lines[4], '5:200|{"name":"alice","age":30}', "case 5: valid form");
    same(lines[5], "6:400|missing field 'age' at $", "case 6: wrong=1 form");
    same(lines[6], "7:400|missing field 'age' at $", "case 7: {notjson=1");
    same(
      lines[7],
      '8:400|field \'age\' isn\'t a number: "nope"',
      "case 8: bad number in form",
    );
    same(lines[8], '9:200|{"name":"alice","age":30}', "case 9: valid JSON");
    same(lines[9], "10:200|{}", "case 10: all-optional accepted unchanged");
    same(
      lines[10],
      "11:400|missing field 'name' at $",
      "case 11: multipart missing field",
    );
    same(lines[11], "12:" + hint, "case 12: streamed JSON as form");
  },
  { timeout: 120_000 },
);
