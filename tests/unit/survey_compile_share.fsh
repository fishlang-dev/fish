import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  formatReport,
  formatReportMarkdown,
  readReport,
  survey,
  type CompileShare,
  type Report,
} from "../../src/survey.fsh";
import {
  compileShare,
  TRIAL_SAMPLE_LIMIT,
  trial,
  type Trial,
} from "../../src/trial.fsh";
import { same } from "./support.fsh";

function project(files: Ref<[string, string][]>): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "survey-compile-"));
    for (const [path, text] of files) {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), text);
    }
  } catch (e) {
    assert(false, `can't write a project: ${e.message}`);
  }
  return dir;
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function triedNames(t: Ref<Trial>): string[] {
  let out: string[] = [];
  for (const f of t.tried) out.push(`${f.name}:${f.result}`);
  return out;
}

test("trial counts route handlers and top-level statements instead of passing over them", () => {
  const dir = project([
    [
      "service.ts",
      '"use strict";\nimport { Hono } from "hono";\n\nconst port = 3000;\nconst app = new Hono();\n\napp.get("/health", (c) => c.json({ ok: true }));\napp.post("/items", async (c) => {\n  const body = await c.req.json();\n  return c.json(body, 201);\n});\n\nconsole.log(port);\n\napp.listen(port);\n',
    ],
  ]);
  const t = trial(dir);
  same(
    `${t.functions} ${t.compiled} ${t.refused} ${t.untried}`,
    "4 1 0 3",
    "route handlers, top-level console.log, and app.listen are counted",
  );
  same(
    triedNames(t).join(", "),
    "GET /health:untried, POST /items:untried, console.log:compiles, app.listen:untried",
    "names and results",
  );
  done(dir);
});

test("survey shows compile share beside the letter grade for a small service with routes and top-level statements", () => {
  const dir = project([
    [
      "server.ts",
      'function formatStatus(code: number): string {\n  return `status ${code}`;\n}\n\nconsole.log(formatStatus(200));\n\napp.get("/health", (c) => c.text("ok"));\napp.post("/items", (c) => c.text("created"));\n\nif (1) {\n  console.log("truthy");\n}\n',
    ],
  ]);
  const r = survey(dir, [], true);
  same(r.grade ?? "none", "A", "letter grade");
  const c: Ref<CompileShare | undefined> = r.compile;
  assert(c !== undefined, "compile share should be populated");
  same(
    `${c!.files} ${c!.totalFiles} ${c!.sampled} ${c!.units} ${c!.compiled} ${c!.refused} ${c!.untried}`,
    "1 1 false 5 2 3 0",
    "compile share counts",
  );
  assert(c!.share === 40, `expected 40%, got ${c!.share}`);
  assert(c!.refusals.length === 2, `expected 2 refusals, got ${c!.refusals.length}`);
  same(
    `${c!.refusals[0]!.functions} ${c!.refusals[0]!.refusal}`,
    "2 E0401 cannot find 'app'",
    "top blocking refusal",
  );
  const text = formatReport(r);
  assert(
    text.includes("grade A (score 0 per 1000 lines); 2 of 5 tried compile (40%)"),
    text,
  );
  assert(text.includes("top compile refusals"), text);
  assert(text.includes("E0401 cannot find 'app'"), text);
  assert(text.includes("server.ts:7:"), text);
  const md = formatReportMarkdown(r);
  assert(
    md.includes("**Grade A** (score 0 per 1000 lines); 2 of 5 tried compile (40%)"),
    md,
  );
  assert(md.includes("#### Top compile refusals"), md);
  assert(md.includes("E0401 cannot find 'app'"), md);
  done(dir);
});

test("survey deterministically samples large projects and reports sampling beside the grade", () => {
  let files: [string, string][] = [];
  const total: usize = TRIAL_SAMPLE_LIMIT + 3;
  for (let i: usize = 0; i < total; i++) {
    const pad = i < 10 ? `0${i}` : `${i}`;
    files.push([
      `mod_${pad}.ts`,
      `export function f${i}(n: number): number {\n  return n + ${i};\n}\n`,
    ]);
  }
  const dir = project(files);
  const first = survey(dir, [], true);
  const c: Ref<CompileShare | undefined> = first.compile;
  assert(c !== undefined, "compile share should be populated");
  same(
    `${c!.sampled} ${c!.files} ${c!.totalFiles} ${c!.compiled} ${c!.refused}`,
    `true ${TRIAL_SAMPLE_LIMIT} ${total} ${TRIAL_SAMPLE_LIMIT} 0`,
    "sampled counts",
  );
  assert(c!.share === 100, `expected 100%, got ${c!.share}`);
  const text = formatReport(first);
  assert(
    text.includes(
      `sampled ${TRIAL_SAMPLE_LIMIT} of ${total} files`,
    ),
    text,
  );
  const md = formatReportMarkdown(first);
  assert(
    md.includes(
      `sampled ${TRIAL_SAMPLE_LIMIT} of ${total} files`,
    ),
    md,
  );
  // Explicit smaller limit also samples deterministically.
  let paths: string[] = [];
  for (let i: usize = 0; i < total; i++) {
    const pad = i < 10 ? `0${i}` : `${i}`;
    paths.push(join(dir, `mod_${pad}.ts`));
  }
  const smallA = compileShare(dir, paths, 4);
  const smallB = compileShare(dir, paths, 4);
  same(
    `${smallA.sampled} ${smallA.files} ${smallA.totalFiles} ${smallA.compiled}`,
    `true 4 ${total} 4`,
    "custom sample limit",
  );
  same(
    JSON.stringify(smallA),
    JSON.stringify(smallB),
    "sampling is deterministic",
  );
  done(dir);
});

test("survey JSON output includes compile share without breaking existing Report consumers", () => {
  const dir = project([
    [
      "a.ts",
      'export function ok(x: number): number {\n  return x + 1;\n}\n\nexport function bad(x: number): number {\n  if (x) return 1;\n  return 0;\n}\n',
    ],
  ]);
  const r = survey(dir, [], true);
  same(`${r.version}`, "3", "report version unchanged for existing JSON consumers");
  const json = JSON.stringify(r);
  try {
    const parsed = JSON.parse<Report>(json);
    assert(parsed.compile !== undefined, "parsed report has compile field");
    same(
      `${parsed.compile!.files} ${parsed.compile!.totalFiles} ${parsed.compile!.sampled} ${parsed.compile!.units} ${parsed.compile!.compiled} ${parsed.compile!.refused} ${parsed.compile!.untried}`,
      "1 1 false 2 1 1 0",
      "compile JSON fields",
    );
    assert(parsed.compile!.share === 50, `expected 50, got ${parsed.compile!.share}`);
    assert(parsed.compile!.refusals.length === 1, "one refusal in JSON");
    const saved = readReport(json);
    same(`${saved.version} ${saved.files}`, "3 1", "readReport still parses JSON with compile");
  } catch (e) {
    assert(false, `JSON round-trip failed: ${e.message}`);
  }
  done(dir);
});
