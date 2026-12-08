// case: markdown_blocks
// ATX and setext headings, a paragraph across lines, a block quote with a lazy line, a thematic
// break; a tight and a loose list, an ordered list starting at 7; a fenced block with its
// language and an indented block, a tab counting to the next multiple of four.
// expect: "<h1>Title</h1>\n<h2>Sub</h2>\n<p>One\ntwo</p>\n<blockquote>\n<p>quoted\nlazy</p>\n</blockquote>\n<hr />\n"
// expect: "<ul>\n<li>a</li>\n<li>b</li>\n</ul>\n<ol>\n<li>\n<p>x</p>\n</li>\n<li>\n<p>y</p>\n</li>\n</ol>\n<ol start=\"7\">\n<li>seven</li>\n</ol>\n"
// expect: "<pre><code class=\"language-ts\">const a = 1 &lt; 2;\n</code></pre>\n<pre><code>indented\ncode\n</code></pre>\n"
import { markdownToHtml } from "std:markdown";
function main() {
  console.log(JSON.stringify(markdownToHtml("# Title #\n\nSub\n---\n\nOne\ntwo\n\n> quoted\nlazy\n\n***\n")));
  console.log(JSON.stringify(markdownToHtml("- a\n- b\n\n1. x\n\n2. y\n\n7) seven\n")));
  console.log(JSON.stringify(markdownToHtml("```ts extra\nconst a = 1 < 2;\n```\n\n    indented\n\tcode\n")));
}

// case: markdown_inlines
// Emphasis, strong and both, a code span, intraword `_` left alone, escapes; an inline link with
// a title, full and shortcut references to a definition after them, an image whose
// alt is its text, URI and email autolinks percent-encoded; hard breaks, entities, an unknown
// entity kept as text and &#0; read as U+FFFD.
// expect: "<p><em>em</em> <strong>strong</strong> <em><strong>both</strong></em> <code>a &lt; b</code> foo_bar_ *lit*</p>\n"
// expect: "<p><a href=\"/a?b=c&amp;d\" title=\"T\">inline</a> <a href=\"/r\" title=\"Title\">ref</a> <a href=\"/r\" title=\"Title\">Ref</a> <img src=\"/i.png\" alt=\"alt x\" title=\"pic\" /> <a href=\"https://x.y/%C3%A4\">https://x.y/ä</a> <a href=\"mailto:me@x.y\">me@x.y</a></p>\n"
// expect: "<p>line<br />\nbreak<br />\nend © © &amp;bogus; �</p>\n"
import { markdownToHtml } from "std:markdown";
function main() {
  console.log(JSON.stringify(markdownToHtml("*em* __strong__ ***both*** `a < b` foo_bar_ \\*lit\\*")));
  console.log(JSON.stringify(markdownToHtml("[inline](/a?b=c&d \"T\") [ref][Ref] [Ref] ![alt *x*](/i.png 'pic') <https://x.y/ä> <me@x.y>\n\n[ref]: /r 'Title'")));
  console.log(JSON.stringify(markdownToHtml("line  \nbreak\\\nend &copy; &#169; &bogus; &#0;")));
}

// case: markdown_raw_html
// Raw HTML is escaped by default and the text around it still parsed as Markdown, and links to
// javascript: and non-image data: URLs lose their destination; `html: true` passes both through.
// expect: "<p>&lt;div onclick=&quot;x()&quot;&gt;\n<em>hi</em>\n&lt;/div&gt;</p>\n<p>A &lt;b&gt;tag&lt;/b&gt;, <a>js</a>, <img src=\"data:image/png;base64,AA\" alt=\"img\" /> and <a>data</a>.</p>\n"
// expect: "<div onclick=\"x()\">\n*hi*\n</div>\n<p>A <b>tag</b>, <a href=\"javascript:alert(1)\">js</a>, <img src=\"data:image/png;base64,AA\" alt=\"img\" /> and <a href=\"data:text/html,x\">data</a>.</p>\n"
import { markdownToHtml } from "std:markdown";
function main() {
  const doc = "<div onclick=\"x()\">\n*hi*\n</div>\n\nA <b>tag</b>, [js](javascript:alert(1)), ![img](data:image/png;base64,AA) and [data](data:text/html,x).";
  console.log(JSON.stringify(markdownToHtml(doc)));
  console.log(JSON.stringify(markdownToHtml(doc, { html: true })));
}
