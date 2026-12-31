import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { usageOf } from "../../src/commands.fsh";
import {
  escapeHtml,
  formatReportHtml,
  htmlSurvey,
  surveyHtml,
} from "../../src/surveyhtml.fsh";

function project(files: Ref<[string, string][]>): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "survey-html-"));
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

test("escapeHtml escapes &, <, >, double quotes and single quotes", () => {
  const raw = `<script>alert("x" & 'y')</script>`;
  const got = escapeHtml(raw);
  const want =
    "&lt;script&gt;alert(&quot;x&quot; &amp; &#39;y&#39;)&lt;/script&gt;";
  assert(got === want, `got: ${got}`);
});

test("surveyHtml produces a self-contained HTML5 report with grade, ranked files, dependencies and port order", () => {
  const dir = project([
    [
      "package.json",
      JSON.stringify({
        name: "demo-app",
        dependencies: {
          express: "^4.19.0",
          commander: "^12.0.0",
        },
        devDependencies: {
          "tiny-util": "^1.0.0",
        },
      }),
    ],
    [
      "node_modules/tiny-util/package.json",
      JSON.stringify({ name: "tiny-util", version: "1.0.0" }),
    ],
    ["src/leaf.ts", "export function add(a: number, b: number): number {\n  return a + b;\n}\n"],
    [
      "src/service.ts",
      'import { add } from "./leaf.js";\nexport function run(): number {\n  var x = add(1, 2);\n  return x;\n}\n',
    ],
    [
      "src/app.ts",
      'import { run } from "./service";\nimport { connect } from "node:tls";\nexport function main(): void {\n  const s = connect(443, "example.com");\n  console.log(run(), s);\n}\n',
    ],
  ]);

  const data = htmlSurvey(dir);
  const html = formatReportHtml(data);

  // Self-contained HTML5 structure with no external CDN links.
  assert(html.startsWith("<!DOCTYPE html>\n"), "doctype");
  assert(html.includes("<style>"), "inline style");
  assert(!html.includes("<link "), "no external stylesheet link");
  assert(!html.includes("<script"), "no script tags");

  // Project name, grade and summary KPIs.
  assert(html.includes("<title>Fish survey: demo-app</title>"), "title");
  assert(html.includes("<h1>Fish survey: demo-app</h1>"), "heading");
  assert(html.includes("Grade "), "grade badge");
  assert(html.includes("per 1000 lines"), "readiness score");
  assert(html.includes("Files ranked by readiness"), "files section");
  assert(html.includes("Suggested port order"), "port order section");
  assert(html.includes("Dependencies"), "dependencies section");

  // Files ranked by readiness: ready files (leaf.ts, service.ts) come before waiting (app.ts).
  assert(data.files.length === 3, `expected 3 files, got ${data.files.length}`);
  assert(data.files[0]!.file === "src/leaf.ts", `first ready: ${data.files[0]!.file}`);
  assert(data.files[1]!.file === "src/service.ts", `second ready: ${data.files[1]!.file}`);
  assert(data.files[2]!.file === "src/app.ts", `waiting file: ${data.files[2]!.file}`);
  assert(data.files[2]!.blockers.length > 0, "app.ts has blockers");
  assert(html.includes("badge-ok\">ready</span>"), "ready badge");
  assert(html.includes("badge-warn\">waiting</span>"), "waiting badge");

  // Suggested port order: leaf-first topological order leaf -> service -> app.
  assert(data.order.length === 3, `expected 3 port steps, got ${data.order.length}`);
  assert(data.order[0]!.file === "src/leaf.ts", `step 1: ${data.order[0]!.file}`);
  assert(data.order[0]!.dependsOn.length === 0, "leaf has no internal deps");
  assert(data.order[0]!.usedBy === 1, `leaf usedBy: ${data.order[0]!.usedBy}`);
  assert(data.order[1]!.file === "src/service.ts", `step 2: ${data.order[1]!.file}`);
  assert(data.order[1]!.dependsOn.includes("src/leaf.ts"), "service depends on leaf");
  assert(data.order[2]!.file === "src/app.ts", `step 3: ${data.order[2]!.file}`);
  assert(data.order[2]!.dependsOn.includes("src/service.ts"), "app depends on service");

  // Dependencies table and Node built-ins.
  assert(html.includes("<code>express</code>"), "express listed");
  assert(html.includes("serve and Router"), "express std equivalent");
  assert(html.includes("<code>commander</code>"), "commander listed");
  assert(
    html.includes("std:util") && html.includes("parseArgs"),
    "commander std equivalent",
  );
  assert(html.includes("<code>tiny-util</code>"), "tiny-util listed");
  assert(html.includes("<code>node:tls</code>"), "node:tls builtin listed");

  done(dir);
});

test("portOrder breaks ties among leaves by readiness and handles import cycles", () => {
  const dir = project([
    [
      "src/blocked_leaf.ts",
      'import { connect } from "node:tls";\nexport const s = connect(443, "a");\n',
    ],
    ["src/clean_leaf.ts", "export const ok = 1;\n"],
    ["src/cycle_a.ts", 'import { b } from "./cycle_b";\nexport const a = b + 1;\n'],
    ["src/cycle_b.ts", 'import { a } from "./cycle_a";\nexport const b = a + 1;\n'],
  ]);

  const data = htmlSurvey(dir);
  assert(data.order.length === 4, `all 4 files ordered, got ${data.order.length}`);
  assert(
    data.order[0]!.file === "src/clean_leaf.ts",
    `clean leaf should be first, got ${data.order[0]!.file}`,
  );
  assert(
    data.order[1]!.file === "src/blocked_leaf.ts",
    `blocked leaf should be second, got ${data.order[1]!.file}`,
  );
  assert(
    data.order[2]!.cycle === true,
    "cycle step should be marked as cycle",
  );
  const html = formatReportHtml(data);
  assert(html.includes(">cycle</span>"), "cycle badge rendered in HTML");

  done(dir);
});

test("surveyHtml escapes XSS payloads in project name, filenames and dependency names", () => {
  const evilName = `<script>alert("xss")</script> & 'co'`;
  const evilPkg = `<img src=x onerror="alert('p')">&co`;
  const evilFile = `src/a&b'c"d<script>.ts`;
  const dir = project([
    [
      "package.json",
      JSON.stringify({
        name: evilName,
        dependencies: {
          [evilPkg]: `"1.0.0" <beta> & 'rc'`,
        },
      }),
    ],
    [evilFile, 'export const x = eval("1");\n'],
  ]);

  const html = surveyHtml(dir);
  assert(!html.includes("<script>"), "raw <script> must not appear in HTML");
  assert(!html.includes("<img "), "raw <img> must not appear in HTML");
  assert(
    html.includes("&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt; &amp; &#39;co&#39;"),
    "escaped project name present",
  );
  assert(
    html.includes("&lt;img src=x onerror=&quot;alert(&#39;p&#39;)&quot;&gt;&amp;co"),
    "escaped package name present",
  );
  assert(
    html.includes("src/a&amp;b&#39;c&quot;d&lt;script&gt;.ts"),
    "escaped filename present",
  );

  done(dir);
});

test("survey command usage includes --html and -o", () => {
  const u = usageOf("survey");
  assert(u.includes("--html"), `missing --html in usage: ${u}`);
  assert(u.includes("-o <out.html>"), `missing -o <out.html> in usage: ${u}`);
});
