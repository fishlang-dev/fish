// std:sanitize over hostile inputs: with links and images allowed, no output holds a script or
// style tag, an event handler or a javascript: URL, and sanitizing the output again changes nothing.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { sanitizeHtml } from "std:sanitize";
const PAYLOADS = [
  "<script>alert(1)</script>",
  "<ScRiPt src=//x></sCrIpT>",
  "<img src=x onerror=alert(1)>",
  "<img src=x onerror=alert(1)",
  "<a href=javascript:alert(1)>x</a>",
  "<a href=\\" javascript:alert(1)\\">x</a>",
  "<a href=\\"java\\tscript:alert(1)\\">x</a>",
  "<a href=\\"&#x6a;&#x61;&#x76;&#x61;script:alert(1)\\">x</a>",
  "<a href=\\"&#106&#97&#118&#97script:alert(1)\\">x</a>",
  "<a href=\\"javascript&colon;alert(1)\\">x</a>",
  "<a href=\\"&NewLine;javascript:alert(1)\\">x</a>",
  "<img srcset=\\"/ok 1x, javascript:alert(1) 2x\\" src=/ok>",
  "<svg onload=alert(1)><a xlink:href=javascript:alert(1)>x</a></svg>",
  "<p title=\\"</p><script>alert(1)</script>\\">x</p>",
  "<noscript><p title=\\"</noscript><img src=x onerror=alert(1)>\\"></noscript>",
  "<style>@import 'javascript:alert(1)'</style>",
  "<!--><script>alert(1)</script>-->",
  "<!-- --!><script>alert(1)</script>",
  "<textarea></textarea><script>alert(1)</script></textarea>",
  "<a href=\\"x\\" ONCLICK=\\"alert(1)\\" onmouseover = alert(1)>x</a>",
  "<<script>alert(1)//<</script>",
  "<a/href=javascript:alert(1)>x</a>",
  "<iframe srcdoc=\\"<script>alert(1)</script>\\"></iframe>",
];
function main() {
  const allow: Record<string, string[]> = { a: ["href", "title", "onclick", "onmouseover"], img: ["src", "srcset", "onerror"], p: ["title"], svg: ["onload"], iframe: ["srcdoc"], noscript: [], textarea: [] };
  for (const p of PAYLOADS) {
    const once = sanitizeHtml(p, { allow: allow.clone() });
    const lower = once.toLowerCase();
    const bad = lower.includes("<script") || lower.includes("<style") || lower.includes("javascript:") || / on[a-z]+=/.test(lower) || lower.includes("srcdoc");
    const again = sanitizeHtml(once, { allow: allow.clone() });
    if (bad || again !== once) console.log(\`\${JSON.stringify(p)} gave \${JSON.stringify(once)}, then \${JSON.stringify(again)}\`);
  }
  console.log(\`\${PAYLOADS.length} inert\`);
}
`;

test(
  "sanitizeHtml leaves no script, handler or javascript: URL, and is idempotent",
  () => {
    const dir = scratch("fish-sanitize-");
    const out = built(dir, "main", PROGRAM);
    const run = spawnSync(out, []);
    same(text(run.stderr), "", "stderr");
    same(text(run.stdout), "23 inert\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
