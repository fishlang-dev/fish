// Unit and end-to-end integration tests for the registry documentation site: capability-sandboxed
// `fishc doc` generation, doc-test execution and SVG/JSON badging, versioned doc hosting with
// path-traversal and CSP/sandbox protection, and cross-package documentation search.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  badgeInfoFor,
  badgeSvgHeaders,
  bwrapSandboxArgs,
  contentTypeForDoc,
  docSandboxProfile,
  docSecurityHeaders,
  doctestSandboxProfile,
  extractSymbolsFromModuleHtml,
  parseDoctestReport,
  renderBadgeJson,
  renderBadgeSvg,
  renderSearchPage,
  resolveSandboxLauncher,
  safeDocRelPath,
  searchDocEntries,
  searchPageSecurityHeaders,
  type DocSearchEntry,
} from "../../registry/docs.fsh";
import {
  fishc,
  fishcPath,
  freePort,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";

test("safeDocRelPath allows safe doc paths and rejects traversal, encoding tricks, and unsafe extensions", () => {
  same(safeDocRelPath("") ?? "null", "index.html", "empty defaults to index");
  same(safeDocRelPath("/") ?? "null", "index.html", "slash defaults to index");
  same(safeDocRelPath("index.html") ?? "null", "index.html", "index.html");
  same(safeDocRelPath("src_lib.html") ?? "null", "src_lib.html", "module html");
  same(
    safeDocRelPath("search-index.json") ?? "null",
    "search-index.json",
    "search index json",
  );
  same(safeDocRelPath("sub/page.css") ?? "null", "sub/page.css", "nested css");

  const rejected = [
    "../secret.html",
    "../../registry.db",
    "..%2F..%2Fetc%2Fpasswd",
    "%2e%2e/index.html",
    "foo/../../bar.html",
    "foo\\bar.html",
    "index.html\0.html",
    "index.html%00.html",
    "src_lib.js",
    "src_lib.svg",
    "src_lib.fsh",
    "%ZZinvalid.html",
    "a//b.html",
    "./index.html",
  ];
  for (const bad of rejected) {
    assert(safeDocRelPath(bad) === null, `expected rejection for '${bad}'`);
  }
});

test("doc security headers enforce opaque-origin CSP sandboxing without scripts or same-origin", () => {
  same(
    contentTypeForDoc("index.html"),
    "text/html; charset=utf-8",
    "html content-type",
  );
  same(
    contentTypeForDoc("search-index.json"),
    "application/json; charset=utf-8",
    "json content-type",
  );
  same(
    contentTypeForDoc("style.css"),
    "text/css; charset=utf-8",
    "css content-type",
  );

  const headers = docSecurityHeaders("text/html; charset=utf-8");
  const csp = headers.get("content-security-policy") ?? "";
  assert(csp.includes("sandbox;"), `missing sandbox directive: ${csp}`);
  assert(csp.includes("default-src 'none'"), `missing default-src: ${csp}`);
  assert(
    csp.includes("frame-ancestors 'none'"),
    `missing frame-ancestors: ${csp}`,
  );
  assert(
    !csp.includes("allow-scripts"),
    `must not allow scripts in hosted package docs: ${csp}`,
  );
  assert(
    !csp.includes("allow-same-origin"),
    `must not allow same-origin in hosted package docs: ${csp}`,
  );
  same(
    headers.get("x-content-type-options") ?? "",
    "nosniff",
    "nosniff header",
  );
  same(headers.get("x-frame-options") ?? "", "DENY", "frame options");
  same(headers.get("referrer-policy") ?? "", "no-referrer", "referrer policy");
  same(
    headers.get("cross-origin-opener-policy") ?? "",
    "same-origin",
    "coop header",
  );

  const searchHeaders = searchPageSecurityHeaders();
  assert(
    (searchHeaders.get("content-security-policy") ?? "").includes(
      "default-src 'none'",
    ),
    "search page csp",
  );
  const svgHeaders = badgeSvgHeaders();
  same(
    svgHeaders.get("content-type") ?? "",
    "image/svg+xml; charset=utf-8",
    "badge content-type",
  );
});

test("capability sandbox profiles deny network, confine reads/writes, and fail closed without a sandbox binary", () => {
  const docSb = docSandboxProfile("/opt/fish/bin", "/tmp/pkg", "/tmp/out");
  assert(docSb.includes("(deny network*)"), "doc sandbox denies network");
  assert(docSb.includes("(deny process-fork)"), "doc sandbox denies fork");
  assert(
    docSb.includes('(deny process-exec* (require-not (literal (param "PROGRAM"))))'),
    "doc sandbox denies exec outside program",
  );
  assert(
    docSb.includes('(subpath "/tmp/out")'),
    "doc sandbox allows writes only to outDir",
  );
  assert(
    !docSb.includes('(deny file-write* (require-not (require-any (subpath "/dev") (subpath "/tmp/pkg"))))'),
    "doc sandbox keeps srcDir read-only",
  );
  assert(
    docSb.includes("(deny file-read-data"),
    "doc sandbox restricts file reads",
  );

  const testSb = doctestSandboxProfile("/opt/fish/bin", "/tmp/pkg", "/tmp/work");
  assert(testSb.includes("(deny network*)"), "doctest sandbox denies network");
  assert(
    testSb.includes('(deny file-write* (require-not (require-any (subpath "/dev") (subpath "/tmp/work"))))'),
    "doctest sandbox confines writes to workDir",
  );
  assert(
    testSb.includes("(deny file-read-data"),
    "doctest sandbox denies reading arbitrary host files",
  );
  assert(
    testSb.includes('(subpath "/Library/Developer/CommandLineTools")') &&
      testSb.includes('(subpath "/Applications/Xcode.app")') &&
      testSb.includes('(subpath "/opt/fish/bin")') &&
      testSb.includes('(subpath "/tmp/pkg")') &&
      testSb.includes('(subpath "/tmp/work")'),
    "doctest sandbox allows only toolchain, fishc, package, and workDir reads",
  );

  const bwrapArgs = bwrapSandboxArgs(
    "/opt/fish/bin",
    "/tmp/pkg",
    "/tmp/out",
    ["/opt/fish/bin/fishc", "doc", "-o", "/tmp/out"],
  );
  const joined = bwrapArgs.join(" ");
  assert(
    !joined.includes("--ro-bind / /"),
    "bwrap must never bind-mount root filesystem",
  );
  assert(
    joined.includes("--unshare-net") &&
      joined.includes("--unshare-pid") &&
      joined.includes("--unshare-ipc") &&
      joined.includes("--unshare-uts") &&
      joined.includes("--die-with-parent") &&
      joined.includes("--new-session") &&
      joined.includes("--tmpfs /tmp") &&
      joined.includes("--ro-bind-try /usr /usr"),
    `bwrap args missing namespace or narrow mount flags: ${joined}`,
  );
  assert(
    joined.indexOf("--tmpfs /tmp") < joined.indexOf("--bind /tmp/out /tmp/out"),
    "writable bind mount must come after --tmpfs /tmp",
  );

  // Fail-closed launcher resolution when sandbox binary is missing or OS is unsupported.
  assert(
    resolveSandboxLauncher("darwin", null, "/usr/bin/bwrap") === null,
    "darwin without sandbox-exec must fail closed",
  );
  assert(
    resolveSandboxLauncher("linux", "/usr/bin/sandbox-exec", null) === null,
    "linux without bwrap must fail closed",
  );
  assert(
    resolveSandboxLauncher("win32", "/usr/bin/sandbox-exec", "/usr/bin/bwrap") === null,
    "unsupported platform must fail closed",
  );
  const macLauncher = resolveSandboxLauncher("darwin", "/usr/bin/sandbox-exec", null);
  assert(
    macLauncher !== null && macLauncher.kind === "sandbox-exec",
    "darwin with sandbox-exec resolves",
  );
  const linuxLauncher = resolveSandboxLauncher("linux", null, "/usr/bin/bwrap");
  assert(
    linuxLauncher !== null && linuxLauncher.kind === "bwrap",
    "linux with bwrap resolves",
  );
});

test("extractSymbolsFromModuleHtml parses top-level items, class members, signatures, and summaries", () => {
  const html = `<!doctype html><html><body>
<p><a href="index.html">index</a></p>
<h1>src/math.fsh</h1>
<div class="item" id="add"><span class="kind">function</span><pre><code>export function add(a: i64, b: i64): i64</code></pre>
<p>Adds two numbers &amp; returns the sum.</p>
<pre><code>console.log(add(1, 2));</code></pre>
</div>
<div class="item" id="Vector"><span class="kind">class</span><pre><code>export class Vector</code></pre>
<p>A 2D vector.</p>
<div class="member"><span class="kind">method</span><pre><code>length(): f64</code></pre>
<p>Computes Euclidean length.</p>
</div>
</div>
</body></html>`;
  const syms = extractSymbolsFromModuleHtml("src_math.html", html);
  same(String(syms.length), "3", "extracted 3 symbols");
  same(syms[0]!.module, "src/math.fsh", "module name");
  same(syms[0]!.symbol, "add", "function name");
  same(syms[0]!.kind, "function", "function kind");
  same(
    syms[0]!.summary,
    "Adds two numbers & returns the sum.",
    "unescaped summary",
  );
  same(syms[1]!.symbol, "Vector", "class name");
  same(syms[2]!.symbol, "Vector.length", "member qualified name");
  same(syms[2]!.kind, "method", "member kind");
  same(syms[2]!.summary, "Computes Euclidean length.", "member summary");
});

test("parseDoctestReport counts only doc examples and badge renderers format SVG and JSON", () => {
  const passJson = JSON.stringify({
    version: 1,
    passed: 3,
    failed: 0,
    tests: [
      { file: "src/lib.fsh", name: "regular unit test", status: "passed" },
      { file: "src/lib.fsh", name: "doc example at src/lib.fsh:4", status: "passed" },
      { file: "src/lib.fsh", name: "doc example at src/lib.fsh:12", status: "passed" },
    ],
  });
  const p = parseDoctestReport(passJson, 0, "");
  same(p.status, "passed", "passing status");
  same(String(p.passed), "2", "only doc examples counted");
  same(String(p.total), "2", "total doc examples");

  const failJson = JSON.stringify({
    version: 1,
    passed: 1,
    failed: 1,
    tests: [
      { file: "src/lib.fsh", name: "doc example at src/lib.fsh:4", status: "passed" },
      { file: "src/lib.fsh", name: "doc example at src/lib.fsh:12", status: "failed" },
    ],
  });
  const f = parseDoctestReport(failJson, 1, "");
  same(f.status, "failed", "failing status");
  same(String(f.passed), "1", "1 passed");
  same(String(f.failed), "1", "1 failed");

  const passBadge = badgeInfoFor("passed", 2, 0, 0, 2);
  const svg = renderBadgeSvg(passBadge);
  assert(svg.startsWith("<svg "), "valid svg root");
  assert(svg.includes("#2ea043"), "green color");
  assert(svg.includes("2/2 passing"), "passing text");

  const failBadge = badgeInfoFor("failed", 1, 1, 0, 2);
  const failSvg = renderBadgeSvg(failBadge);
  assert(failSvg.includes("#cf222e"), "red color");
  assert(failSvg.includes("1/2 passing (1 failed)"), "failing text");

  const json = renderBadgeJson(passBadge, "mathkit", "1.0.0");
  assert(
    json.includes('"schemaVersion":1') &&
      json.includes('"package":"mathkit"') &&
      json.includes('"passed":2'),
    json,
  );

  // Raw untrusted stderr must never be exposed in public detail.
  const errEmpty = parseDoctestReport("", 1, "SECRET_HOST_TOKEN_LEAK");
  same(errEmpty.status, "error", "error status on empty stdout");
  same(errEmpty.detail ?? "", "doc tests failed", "generic detail on empty stdout");
  assert(
    !(errEmpty.detail ?? "").includes("SECRET_HOST_TOKEN_LEAK"),
    "stderr must not leak on empty stdout",
  );
  const errBadJson = parseDoctestReport("{bad json", 1, "SECRET_HOST_TOKEN_LEAK");
  same(errBadJson.detail ?? "", "doc tests failed", "generic detail on bad json");
  assert(
    !(errBadJson.detail ?? "").includes("SECRET_HOST_TOKEN_LEAK"),
    "stderr must not leak on bad json",
  );
});

test("searchDocEntries ranks across packages and renderSearchPage escapes untrusted input", () => {
  const entries: DocSearchEntry[] = [
    {
      pkg: "alpha",
      version: "1.0.0",
      module: "src/lib.fsh",
      page: "src_lib.html",
      symbol: "parseNumber",
      kind: "function",
      signature: "export function parseNumber(s: string): i64",
      summary: "Parses a decimal integer.",
      snippet: "Parses a decimal integer from text.",
      doctestStatus: "passed",
    },
    {
      pkg: "beta",
      version: "2.0.0",
      module: "src/parse.fsh",
      page: "src_parse.html",
      symbol: "parse",
      kind: "function",
      signature: "export function parse(input: string): Ast",
      summary: "Parses an expression.",
      snippet: "Parses an expression tree.",
      doctestStatus: "passed",
    },
    {
      pkg: "gamma",
      version: "0.5.0",
      module: "src/types.fsh",
      page: "src_types.html",
      symbol: "Parser",
      kind: "class",
      signature: "export class Parser",
      summary: "Stateful parser for tokens.",
      snippet: "Stateful parser for tokens.",
      doctestStatus: "none",
    },
  ];

  const hits = searchDocEntries(entries, "parse", "", "", 10);
  same(String(hits.length), "3", "all three match 'parse'");
  same(hits[0]!.symbol, "parse", "exact symbol match ranks first");
  same(hits[0]!.pkg, "beta", "beta owns exact match");

  const classOnly = searchDocEntries(entries, "parse", "", "class", 10);
  same(String(classOnly.length), "1", "kind filter");
  same(classOnly[0]!.symbol, "Parser", "only Parser class returned");

  const pkgOnly = searchDocEntries(entries, "parse", "alpha", "", 10);
  same(String(pkgOnly.length), "1", "package filter");
  same(pkgOnly[0]!.symbol, "parseNumber", "only alpha symbol returned");

  // Query length (>200 chars) and term count (>10 terms) are bounded without failing.
  const longQuery =
    "parse " + "parse ".repeat(20) + "nonexistent_tail_term_beyond_cap";
  const boundedHits = searchDocEntries(entries, longQuery, "", "", 10);
  same(String(boundedHits.length), "3", "terms beyond cap are ignored");

  const xssPage = renderSearchPage(
    '<script>alert("xss")</script>',
    "",
    "",
    [],
    [],
  );
  assert(
    !xssPage.includes('<script>alert("xss")</script>'),
    "raw script tag must be escaped",
  );
  assert(
    xssPage.includes("&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt;"),
    "escaped query rendered",
  );
});

const E2E_SCRIPT = String.raw`set -u
reg="$1"; port="$2"; fishc="$3"
export REGISTRY_DB="$PWD/registry.db" REGISTRY_ARCHIVES="$PWD/archives" REGISTRY_DOCS="$PWD/docs" REGISTRY_PORT="$port" FISH_CACHE_DIR="$PWD/cache" REGISTRY_FISHC="$fishc"
export FISH_REGISTRY_TOKEN=$("$reg" token ann)
"$reg" 2>server.log & pid=$!
trap 'kill $pid 2>/dev/null' EXIT
base="http://127.0.0.1:$port"
for i in $(seq 100); do curl -s -o /dev/null "$base/index/config.json" && break; sleep 0.1; done
g() { git -c user.name=t -c user.email=t@t "$@"; }

# Package 1: mathkit 1.0.0 (passing doctests + XSS text in doc comment)
mkdir -p mathkit/src
cat > mathkit/fish.toml <<EOF
[package]
name = "mathkit"
version = "1.0.0"
description = "Math helpers"
license = "MIT"

[registry]
url = "sparse+$base/index"
EOF
cat > mathkit/src/lib.fsh <<EOF
/** Adds two numbers safely. Avoid <script>alert("xss")</script> in HTML.
 *
 * $(printf '\140\140\140')fsh
 * console.log(add(2, 3));
 * // expect: 5
 * $(printf '\140\140\140')
 */
export function add(a: i64, b: i64): i64 {
  return a + b;
}

/** A two-dimensional vector. */
export class Vector {
  x: i64 = 0;
  y: i64 = 0;
  /** Returns Manhattan norm. */
  norm(): i64 {
    return this.x + this.y;
  }
}
EOF
(cd mathkit && git init -q && g add -A && g commit -qm 1.0.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)

# Package 1 v1.1.0: adds subtract with passing doctest
sed 's/version = "1.0.0"/version = "1.1.0"/' mathkit/fish.toml > mathkit/fish.new && mv mathkit/fish.new mathkit/fish.toml
cat >> mathkit/src/lib.fsh <<EOF

/** Subtracts two numbers.
 *
 * $(printf '\140\140\140')fsh
 * console.log(subtract(10, 4));
 * // expect: 6
 * $(printf '\140\140\140')
 */
export function subtract(a: i64, b: i64): i64 {
  return a - b;
}
EOF
(cd mathkit && g add -A && g commit -qm 1.1.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)

# Package 2: badkit 1.0.0 (failing doctest)
mkdir -p badkit/src
cat > badkit/fish.toml <<EOF
[package]
name = "badkit"
version = "1.0.0"
description = "Broken doctest demo"
license = "MIT"

[registry]
url = "sparse+$base/index"
EOF
cat > badkit/src/lib.fsh <<EOF
/** Always returns forty-two.
 *
 * $(printf '\140\140\140')fsh
 * console.log(answer());
 * // expect: 999
 * $(printf '\140\140\140')
 */
export function answer(): i64 {
  return 42;
}
EOF
(cd badkit && git init -q && g add -A && g commit -qm 1.0.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)

# Package 3: textkit 1.0.0 (no doctests)
mkdir -p textkit/src
cat > textkit/fish.toml <<EOF
[package]
name = "textkit"
version = "1.0.0"
description = "Text helpers"
license = "MIT"

[registry]
url = "sparse+$base/index"
EOF
cat > textkit/src/lib.fsh <<'EOF'
/** Converts a title into a lowercase slug. */
export function slugify(s: string): string {
  return s.toLowerCase().replaceAll(" ", "-");
}
EOF
(cd textkit && git init -q && g add -A && g commit -qm 1.0.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)

# Package 4: errkit 1.0.0 (doctest fails to compile with a unique error marker)
mkdir -p errkit/src
cat > errkit/fish.toml <<EOF
[package]
name = "errkit"
version = "1.0.0"
description = "Compile error doctest demo"
license = "MIT"

[registry]
url = "sparse+$base/index"
EOF
cat > errkit/src/lib.fsh <<EOF
/** Broken example that fails to compile.
 *
 * $(printf '\140\140\140')fsh
 * SECRET_STDERR_MARKER_98765();
 * $(printf '\140\140\140')
 */
export function ok(): i64 { return 1; }
EOF
(cd errkit && git init -q && g add -A && g commit -qm 1.0.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)

# 1. Redirects to latest and version index
echo "latest-redir $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$base/docs/mathkit" | sed "s|$base||")"
echo "ver-redir $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$base/docs/mathkit/1.0.0" | sed "s|$base||")"

# 2. Hosted HTML + CSP sandbox headers + XSS escaping
curl -s -D hdrs.txt "$base/docs/mathkit/1.0.0/src_lib.html" > doc_page.html
grep -i '^content-type:' hdrs.txt | tr -d '\r' | tr '[:upper:]' '[:lower:]'
grep -i '^x-content-type-options:' hdrs.txt | tr -d '\r' | tr '[:upper:]' '[:lower:]'
grep -i '^x-frame-options:' hdrs.txt | tr -d '\r' | tr '[:upper:]' '[:lower:]'
csp=$(grep -i '^content-security-policy:' hdrs.txt | tr -d '\r')
case "$csp" in *"sandbox;"*"default-src 'none'"*) echo "csp-sandbox ok";; *) echo "csp-sandbox bad: $csp";; esac
case "$csp" in *allow-scripts*|*allow-same-origin*) echo "csp-unsafe";; *) echo "csp-isolated ok";; esac
case "$(cat doc_page.html)" in *"&lt;script&gt;"*) echo "xss-escaped ok";; *) echo "xss-escaped missing";; esac
case "$(cat doc_page.html)" in *'<script>alert'*) echo "xss-raw bad";; *) echo "xss-no-raw ok";; esac

# 3. Path traversal and disallowed extension protection
echo "trav1 $(curl -s -o /dev/null -w '%{http_code}' --path-as-is "$base/docs/mathkit/1.0.0/..%2F..%2Fregistry.db")"
echo "trav2 $(curl -s -o /dev/null -w '%{http_code}' --path-as-is "$base/docs/mathkit/1.0.0/..%5Cregistry.db")"
echo "badext $(curl -s -o /dev/null -w '%{http_code}' "$base/docs/mathkit/1.0.0/evil.js")"

# 4. Doc-test badges (SVG + JSON) and metadata API
math_svg=$(curl -s "$base/badge/mathkit/1.1.0/doctests.svg")
case "$math_svg" in *"#2ea043"*"2/2 passing"*) echo "mathkit-badge ok";; *) echo "mathkit-badge bad: $math_svg";; esac
math_latest_json=$(curl -s "$base/badge/mathkit/doctests.json")
case "$math_latest_json" in *'"version":"1.1.0"'*'"status":"passed"'*'"passed":2'*) echo "mathkit-json ok";; *) echo "mathkit-json bad: $math_latest_json";; esac
bad_svg=$(curl -s "$base/badge/badkit/1.0.0/doctests.svg")
case "$bad_svg" in *"#cf222e"*"0/1 passing (1 failed)"*) echo "badkit-badge ok";; *) echo "badkit-badge bad: $bad_svg";; esac
text_svg=$(curl -s "$base/badge/textkit/1.0.0/doctests.svg")
case "$text_svg" in *"#6e7781"*"no doctests"*) echo "textkit-badge ok";; *) echo "textkit-badge bad: $text_svg";; esac
err_meta=$(curl -s "$base/api/v1/docs/errkit/1.0.0")
case "$err_meta" in *SECRET_STDERR_MARKER_98765*) echo "errkit-no-leak bad: $err_meta";; *'"doctestStatus":"error"'*'"detail":"doc tests failed"'*) echo "errkit-no-leak ok";; *) echo "errkit-no-leak other: $err_meta";; esac

# 5. Cross-package search API and HTML page
s_slug=$(curl -s "$base/api/v1/docs/search?q=slugify")
case "$s_slug" in *'"package":"textkit"'*'"symbol":"slugify"'*) echo "search-slugify ok";; *) echo "search-slugify bad: $s_slug";; esac
s_pkg=$(curl -s "$base/api/v1/docs/search?pkg=mathkit&q=add")
case "$s_pkg" in *'"package":"mathkit"'*'"symbol":"add"'*) echo "search-pkg ok";; *) echo "search-pkg bad: $s_pkg";; esac
s_sub=$(curl -s "$base/api/v1/docs/search?q=subtract")
case "$s_sub" in *'"package":"mathkit"'*'"version":"1.1.0"'*'"symbol":"subtract"'*) echo "search-subtract ok";; *) echo "search-subtract bad: $s_sub";; esac
s_cls=$(curl -s "$base/api/v1/docs/search?kind=class")
case "$s_cls" in *'"symbol":"Vector"'*'"kind":"class"'*) echo "search-class ok";; *) echo "search-class bad: $s_cls";; esac
docs_home=$(curl -s "$base/docs")
case "$docs_home" in *"badkit"*"mathkit"*"textkit"*) echo "docs-home ok";; *) echo "docs-home bad";; esac
search_html=$(curl -s "$base/docs/search?q=%3Cscript%3Ealert(1)%3C/script%3E")
case "$search_html" in *"<script>alert"*) echo "search-xss bad";; *"&lt;script&gt;"*) echo "search-xss ok";; *) echo "search-xss other";; esac

# 6. Explicit registry docs CLI pass for deferred doc builds
kill "$pid" 2>/dev/null
wait "$pid" 2>/dev/null || true
REGISTRY_BUILD_DOCS=0 "$reg" 2>server2.log & pid=$!
for i in $(seq 100); do curl -s -o /dev/null "$base/index/config.json" && break; sleep 0.1; done
mkdir -p latekit/src
cat > latekit/fish.toml <<EOF
[package]
name = "latekit"
version = "1.0.0"
description = "Deferred docs"
license = "MIT"

[registry]
url = "sparse+$base/index"
EOF
cat > latekit/src/lib.fsh <<'EOF'
/** Doubles an integer. */
export function twice(n: i64): i64 { return n * 2; }
EOF
(cd latekit && git init -q && g add -A && g commit -qm 1.0.0 && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out)
before_meta=$(curl -s "$base/api/v1/docs/latekit/1.0.0")
case "$before_meta" in *'"docStatus":"pending"'*) echo "deferred-pending ok";; *) echo "deferred-pending bad: $before_meta";; esac
"$reg" docs 2>docs.log
after_meta=$(curl -s "$base/api/v1/docs/latekit/1.0.0")
case "$after_meta" in *'"docStatus":"ready"'*'"doctestStatus":"none"'*) echo "deferred-ready ok";; *) echo "deferred-ready bad: $after_meta";; esac
s_twice=$(curl -s "$base/api/v1/docs/search?q=twice")
case "$s_twice" in *'"package":"latekit"'*'"symbol":"twice"'*) echo "deferred-search ok";; *) echo "deferred-search bad: $s_twice";; esac
`;

test(
  "registry builds sandboxed docs on publish, badges doc tests, hosts versioned docs safely, and searches across packages",
  () => {
    const dir = scratch("fish-registry-docs-");
    const server = join(dir, "registry");
    const made = fishc(root(), ["build", "registry/main.fsh", "-o", server]);
    same(made.err, "", "building the registry");
    const port = freePort();
    const run = spawnSync(
      "sh",
      ["-c", E2E_SCRIPT, "sh", server, String(port), fishcPath()],
      { cwd: dir },
    );
    same(
      text(run.stdout),
      [
        "latest-redir 302 /docs/mathkit/1.1.0/index.html",
        "ver-redir 302 /docs/mathkit/1.0.0/index.html",
        "content-type: text/html; charset=utf-8",
        "x-content-type-options: nosniff",
        "x-frame-options: deny",
        "csp-sandbox ok",
        "csp-isolated ok",
        "xss-escaped ok",
        "xss-no-raw ok",
        "trav1 400",
        "trav2 400",
        "badext 400",
        "mathkit-badge ok",
        "mathkit-json ok",
        "badkit-badge ok",
        "textkit-badge ok",
        "errkit-no-leak ok",
        "search-slugify ok",
        "search-pkg ok",
        "search-subtract ok",
        "search-class ok",
        "docs-home ok",
        "search-xss ok",
        "deferred-pending ok",
        "deferred-ready ok",
        "deferred-search ok",
        "",
      ].join("\n"),
      "e2e registry docs session",
    );
    removed(dir);
  },
  { timeout: 600_000 },
);
