// std:markdown against the CommonMark 0.31.2 spec suite: every example rendered with raw HTML
// allowed, as the spec's examples expect, must give the spec's HTML exactly.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { built, removed, root, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { readFileSync } from "node:fs";
import { markdownToHtml } from "std:markdown";
type Example = { markdown: string; html: string; example: i64; section: string };
function main() {
  try {
    const examples = JSON.parse<Example[]>(readFileSync(process.argv[2]!, "utf8"));
    let passed: i64 = 0;
    for (const e of examples) {
      const got = markdownToHtml(e.markdown, { html: true });
      if (got === e.html) passed += 1;
      else console.log(\`example \${e.example} (\${e.section}): \${JSON.stringify(e.markdown)} gave \${JSON.stringify(got)}, not \${JSON.stringify(e.html)}\`);
    }
    console.log(\`\${passed}/\${examples.length} passed\`);
  } catch (e) {
    console.log("error", e.message);
  }
}
`;

test(
  "markdownToHtml renders every CommonMark 0.31.2 spec example as the spec does",
  () => {
    const dir = scratch("fish-markdown-");
    const out = built(dir, "main", PROGRAM);
    const run = spawnSync(out, [
      join(root(), "tests", "fixtures", "commonmark", "spec-0.31.2.json"),
    ]);
    same(text(run.stderr), "", "stderr");
    same(text(run.stdout), "652/652 passed\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
