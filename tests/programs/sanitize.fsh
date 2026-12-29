// case: sanitize_defaults
// sanitize-html's defaults: its tags kept, `a` keeping href, name and target, every other
// attribute and tag dropped with the text kept; script, style, textarea and option content
// dropped; tags lowercased; unclosed tags closed at the end and stray end tags ignored; text
// decoded and escaped again.
// expect: "<p>Hi <b>there</b> <a href=\"https://x.y/?a=1&amp;b=2\">link</a></p>"
// expect: "<div>ok</div>"
// expect: "<b>bold <i>both</i></b> after <u>unclosed</u>"
// expect: "kept 1 &lt; 2 &amp; 3 &gt; 2"
// expect: "stray &lt; 3 &lt;3   end&lt;/"
import { sanitizeHtml } from "std:sanitize";
function main() {
  console.log(JSON.stringify(sanitizeHtml("<p>Hi <b>there</b> <a href=\"https://x.y/?a=1&amp;b=2\" onclick=\"evil()\" title=\"t\">link</a><img src=x onerror=alert(1)></p>")));
  console.log(JSON.stringify(sanitizeHtml("<DIV Class=x><SCRIPT>alert(1)</SCRIPT><Style>p{}</sTyLe>ok</div>")));
  console.log(JSON.stringify(sanitizeHtml("<b>bold <i>both</b> after</i> <u>unclosed")));
  console.log(JSON.stringify(sanitizeHtml("<select><option>secret</option></select><textarea><b>x</b></textarea>kept 1 < 2 &amp; 3 > 2")));
  console.log(JSON.stringify(sanitizeHtml("</p>stray</> < 3 <3 <?php x ?> <!doctype html> end</")));
}

// case: sanitize_allow
// An allowlist of tags to their attributes, "*" for every tag and `data-*` as a prefix; an `on*`
// handler and srcdoc are dropped even when listed, and script and style are never kept. Schemes
// beyond the defaults are allowed by allowedSchemes; relative and protocol-relative URLs are kept.
// expect: "<p data-id=\"7\" style=\"x\">z</p><img src=\"/a.png\" alt=\"a\" /><img /><a href=\"mailto:a@b.c\">m</a>"
// expect: "<img src=\"data:image/png;base64,AA\" /><a href=\"//cdn.x/y\">p</a><a href=\"/rel\">r</a><a>f</a>"
// expect: ""
// expect: "<iframe src=\"https://x\"></iframe><svg><a>s</a></svg>"
// expect: "<a href=\"x\" title=\"q &quot;&lt;&gt;\">t</a> © © � &amp;bogus; <a href=\"x\">U</a>"
import { sanitizeHtml } from "std:sanitize";
function main() {
  console.log(JSON.stringify(sanitizeHtml("<p data-id=\"7\" style=\"x\" onmouseover=\"y\">z</p><img src=\"/a.png\" srcset=\"/a.png 1x, javascript:x 2x\" alt=\"a\"><img src=\"data:image/png;base64,AA\"><a href=\"mailto:a@b.c\" target=_blank>m</a>", { allow: { p: ["data-*"], img: ["src", "srcset", "alt"], a: ["href", "onclick"], "*": ["style"] } })));
  console.log(JSON.stringify(sanitizeHtml("<img src=\"data:image/png;base64,AA\"><a href=\"//cdn.x/y\">p</a><a href=\"/rel\">r</a><a href=\"ftp://f\">f</a>", { allow: { img: ["src"], a: ["href"] }, allowedSchemes: ["data", "https"] })));
  console.log(JSON.stringify(sanitizeHtml("<script>never</script><style>never</style>", { allow: { script: [], style: [] } })));
  console.log(JSON.stringify(sanitizeHtml("<iframe srcdoc=\"&lt;script&gt;x&lt;/script&gt;\" src=\"https://x\" onload=\"y\"></iframe><svg><a xlink:href=\"javascript:x\">s</a></svg>", { allow: { iframe: ["srcdoc", "src", "onload"], svg: [], a: ["xlink:href"] } })));
  console.log(JSON.stringify(sanitizeHtml("<a href=\"x\" title=\"q &quot;&lt;&gt;\">t</a> &copy; &#169; &#0; &bogus; <A HREF=x>U</A>", { allow: { a: ["href", "title"] } })));
}

// case: sanitize_hostile
// javascript: hidden by character references with and without `;`, by a tab, newline or spaces,
// by case and by &colon;; vbscript: and data: refused by default; the first of two attributes of
// one name kept. A tag the input ends inside is dropped; a quoted value holding markup, comments
// and CDATA stay inert; a noscript's raw text ends at its first end tag, as a browser reads it.
// expect: "<a>a</a><a>b</a><a>c</a><a>d</a><a>e</a><a>f</a>"
// expect: "<a>c</a><a>h</a><a>v</a><a>d</a><a href=\"HTTPS://ok\">ok</a><a href=\"/one\">dup</a>"
// expect: "text "
// expect: "<p>x</p>y"
// expect: "a &lt;b&gt;raw&lt;/b&gt; &lt;p title=&quot;&quot;&gt; T &amp; t"
import { sanitizeHtml } from "std:sanitize";
function main() {
  console.log(JSON.stringify(sanitizeHtml("<a href=\"&#106;avascript:alert(1)\">a</a><a href=\"jav&#x09;ascript:alert(1)\">b</a><a href=\"  JaVaScRiPt:alert(1)\">c</a><a href=\"java&Tab;script:x\">d</a><a href='\njavascript:x'>e</a><a href=\"&#106avascript:x\">f</a>")));
  console.log(JSON.stringify(sanitizeHtml("<a href=\"javascript&colon;alert(1)\">c</a><a href=\"&#x6A&#x61vascript:x\">h</a><a href=\"vbscript:x\">v</a><a href=\"data:text/html,x\">d</a><a href=\"HTTPS://ok\">ok</a><a hReF=\"/one\" HREF=\"javascript:x\">dup</a>")));
  console.log(JSON.stringify(sanitizeHtml("text <img src=x onerror=alert(1)")));
  console.log(JSON.stringify(sanitizeHtml("<p title=\"</p><script>alert(1)</script>\">x</p><!-- <script>alert(1)</script> --><![CDATA[x]]>y")));
  console.log(JSON.stringify(sanitizeHtml("a <xmp><b>raw</b></xmp> <noscript><p title=\"</noscript><img src=x onerror=alert(1)>\"></noscript> <title>T &amp; t</title>")));
}
// case: sanitize_formaction_and_unsafe_attr_name
// formaction is checked as a URL attribute, and wildcard allowlists still drop unsafe attribute names.
// expect: "<button>go</button><button formaction=\"https://ok.example/go\">ok</button><p data-ok=\"2\">hi</p>"
import { sanitizeHtml } from "std:sanitize";
function main() {
  const html = '<button formaction="javascript:alert(1)">go</button><button formaction="https://ok.example/go">ok</button><p data-a"b="1" data-ok="2">hi</p>';
  console.log(JSON.stringify(sanitizeHtml(html, { allow: { button: ["formaction"], p: ["data-*"] } })));
}
