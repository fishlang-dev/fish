// case: markdown_headings_toc
// Heading slug IDs, duplicate deduplication, optional anchor links, TOC extraction, diacritics,
// punctuation-only fallback, and XSS escaping in headings.
// expect: h1:hello-world:Hello, World!
// expect: h2:cafe-creme:Café & Crème
// expect: h2:setup:Setup
// expect: h3:code-emphasis:code & emphasis
// expect: h2:setup-1:Setup
// expect: h2:setup-1-1:Setup 1
// expect: h2:setup-2:Setup
// expect: h2:section:???
// expect: h2:script-alert-1-script:<script>alert(1)</script>
// expect: "<h1 id=\"hello-world\">Hello, World!</h1>\n<h2 id=\"setup\">Setup</h2>\n<h2 id=\"setup-1\">Setup</h2>\n"
// expect: "<h1 id=\"hello-world\">Hello, World! <a class=\"heading-anchor\" href=\"#hello-world\" aria-hidden=\"true\">#</a></h1>\n<h2 id=\"script-alert-1-script\">&lt;script&gt;alert(1)&lt;/script&gt; <a class=\"heading-anchor\" href=\"#script-alert-1-script\" aria-hidden=\"true\">#</a></h2>\n"
// expect: 2 "hello-world" "script-alert-1-script"
import { markdownToHtml, renderMarkdown, tableOfContents } from "std:markdown";
function main() {
  const doc = [
    "# Hello, World!",
    "",
    "## Café & Crème",
    "",
    "## Setup",
    "",
    "### `code` & *emphasis*",
    "",
    "## Setup",
    "",
    "## Setup 1",
    "",
    "## Setup",
    "",
    "## ???",
    "",
    "## <script>alert(1)</script>",
  ].join("\n");
  for (const h of tableOfContents(doc)) {
    console.log(`h${h.level}:${h.id}:${h.text}`);
  }
  console.log(
    JSON.stringify(
      markdownToHtml("# Hello, World!\n\n## Setup\n\n## Setup\n", {
        headingIds: true,
      }),
    ),
  );
  const res = renderMarkdown(
    "# Hello, World!\n\n## <script>alert(1)</script>\n",
    { headingAnchors: true },
  );
  console.log(JSON.stringify(res.html));
  console.log(
    res.headings.length,
    JSON.stringify(res.headings[0]!.id),
    JSON.stringify(res.headings[1]!.id),
  );
}

// case: markdown_highlight
// Syntax highlighting for Fish, TypeScript/JavaScript, JSON/JSONC, and shell; unknown and
// unlabeled code blocks stay plain; HTML characters are escaped in all tokens; option toggles
// highlighting on and off.
// expect: "<pre><code class=\"language-fish\"><span class=\"tok-comment\">// greet</span>\n<span class=\"tok-kw\">function</span> greet(name<span class=\"tok-op\">:</span> <span class=\"tok-type\">string</span>)<span class=\"tok-op\">:</span> <span class=\"tok-type\">i64</span> {\n  <span class=\"tok-kw\">const</span> s <span class=\"tok-op\">=</span> <span class=\"tok-str\">&quot;&lt;script&gt;&quot;</span>;\n  <span class=\"tok-kw\">return</span> <span class=\"tok-num\">42</span>;\n}\n</code></pre>\n"
// expect: "<pre><code class=\"language-ts\"><span class=\"tok-kw\">const</span> xs<span class=\"tok-op\">:</span> <span class=\"tok-type\">Array</span><span class=\"tok-op\">&lt;</span><span class=\"tok-type\">number</span><span class=\"tok-op\">&gt;</span> <span class=\"tok-op\">=</span> [<span class=\"tok-num\">1</span>, <span class=\"tok-num\">2</span>];\n</code></pre>\n"
// expect: "<pre><code class=\"language-json\">{<span class=\"tok-key\">&quot;k&quot;</span>: <span class=\"tok-str\">&quot;v&quot;</span>, <span class=\"tok-key\">&quot;n&quot;</span>: <span class=\"tok-num\">-3.5</span>, <span class=\"tok-key\">&quot;ok&quot;</span>: <span class=\"tok-kw\">true</span>}\n</code></pre>\n"
// expect: "<pre><code class=\"language-jsonc\">{ <span class=\"tok-comment\">/* c */</span> <span class=\"tok-key\">&quot;a&quot;</span>: <span class=\"tok-kw\">null</span> }\n</code></pre>\n"
// expect: "<pre><code class=\"language-sh\"><span class=\"tok-comment\"># run</span>\n<span class=\"tok-kw\">export</span> X<span class=\"tok-op\">=</span><span class=\"tok-num\">1</span> <span class=\"tok-op\">&amp;&amp;</span> echo <span class=\"tok-var\">$X</span> <span class=\"tok-var\">${HOME}</span>\n</code></pre>\n"
// expect: "<pre><code class=\"language-python\">def f(x): return x &lt; 1\n</code></pre>\n<pre><code>plain &lt;b&gt;\n</code></pre>\n"
// expect: "<pre><code class=\"language-fish\">const x = 1 &lt; 2;\n</code></pre>\n"
import { markdownToHtml, renderMarkdown } from "std:markdown";
function main() {
  console.log(
    JSON.stringify(
      markdownToHtml(
        "```fish\n// greet\nfunction greet(name: string): i64 {\n  const s = \"<script>\";\n  return 42;\n}\n```\n",
        { highlight: true },
      ),
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown("```ts\nconst xs: Array<number> = [1, 2];\n```\n").html,
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown('```json\n{"k": "v", "n": -3.5, "ok": true}\n```\n').html,
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown('```jsonc\n{ /* c */ "a": null }\n```\n').html,
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown("```sh\n# run\nexport X=1 && echo $X ${HOME}\n```\n").html,
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown("```python\ndef f(x): return x < 1\n```\n\n```\nplain <b>\n```\n").html,
    ),
  );
  console.log(
    JSON.stringify(
      renderMarkdown("```fish\nconst x = 1 < 2;\n```\n", { highlight: false })
        .html,
    ),
  );
}

// case: site_headings_toc_highlight
// Site pages expose page.headings for layout TOC rendering, emit heading IDs, and highlight code.
// expect: <!DOCTYPE html><html><body><nav><a href="#welcome">Welcome</a><a href="#code">Code</a></nav><h1 id="welcome">Welcome</h1>
// expect: <h2 id="code">Code</h2>
// expect: <pre><code class="language-fsh"><span class="tok-kw">const</span> n<span class="tok-op">:</span> <span class="tok-type">i64</span> <span class="tok-op">=</span> <span class="tok-num">7</span>;
// expect: </code></pre>
// expect: </body></html>
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { buildSite, type Page } from "std:site";
function layout(page: Page): Html {
  return (
    <html>
      <body>
        <nav>
          {page.headings.map((h) => (
            <a href={"#" + h.id}>{h.text}</a>
          ))}
        </nav>
        {page.content}
      </body>
    </html>
  );
}
function main() {
  try {
    const dir = mkdtempSync("/tmp/fish-site-toc-");
    mkdirSync(dir + "/pages", { recursive: true });
    writeFileSync(
      dir + "/pages/index.md",
      "# Welcome\n\n## Code\n\n```fsh\nconst n: i64 = 7;\n```\n",
    );
    buildSite({ root: dir, out: dir + "/dist", layout: layout });
    console.log(readFileSync(dir + "/dist/index.html", "utf8"));
    rmSync(dir, { recursive: true });
  } catch (e) {
    console.log("error", e.message);
  }
}
