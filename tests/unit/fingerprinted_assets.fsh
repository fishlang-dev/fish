// Fingerprinted embedded static assets: content-hashed filenames, CSS url(...) and @import
// rewriting in dependency order, immutable 1-year caching for fingerprinted URLs with uncached
// plain URLs, and compile-time asset("/path") resolution in JSX and Fish code.
import { spawnSync } from "std:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import {
  fingerprintedName,
  lowerStaticEmbeds,
  newFingerprintedAssets,
  normalizeMountPrefix,
  rewriteCssAssetUrls,
} from "../../src/embeds.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { same, text } from "./support.fsh";

const MANIFEST = `[package]
name = "assets-demo"
version = "0.1.0"
entry = "main.fsh"

[comptime]
reads = ["public/**"]
`;

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't create ${path}: ${e.message}`);
  }
}

function writeText(path: string, content: string): void {
  try {
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function freshPkg(prefix: string): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    assert(false, `can't create temp dir: ${e.message}`);
  }
  writeText(join(dir, "fish.toml"), MANIFEST);
  makeDir(join(dir, "public"));
  return dir;
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function buildAndRun(
  dir: string,
  entryName: string,
  removePublicAfterBuild: boolean,
): string {
  const program = join(dir, entryName);
  const out = join(dir, "app_bin");
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), program, out))
      warnings.push(formatError(w, program, "", "warning"));
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, program, ""));
    else assert(false, e.message);
  }
  same(warnings.join("\n"), "", `${entryName} warnings`);
  if (removePublicAfterBuild) {
    try {
      rmSync(join(dir, "public"), { recursive: true, force: true });
    } catch (e) {
      assert(false, `can't remove public: ${e.message}`);
    }
  }
  const ran = spawnSync(out, []);
  same(text(ran.stderr), "", `${entryName} stderr`);
  assert(ran.status === 0, `${entryName} exit code`);
  return text(ran.stdout);
}

function expectCompileError(
  dir: string,
  entryName: string,
  src: string,
  expectedCode: string,
  expectedText: string,
  label: string,
): void {
  const program = join(dir, entryName);
  writeText(program, src);
  let code = "";
  let rendered = "";
  try {
    analyze(cachedSession(), src, program);
  } catch (e) {
    if (e instanceof CompileError) {
      code = e.code;
      rendered = formatError(e, program, src);
    } else {
      assert(false, `${label}: unexpected error ${e.message}`);
    }
  }
  same(code, expectedCode, `${label} code`);
  assert(
    rendered.includes(expectedText),
    `${label}: expected '${expectedText}' in:\n${rendered}`,
  );
}

test("fingerprintedName and normalizeMountPrefix format asset paths consistently", () => {
  same(
    fingerprintedName("app.js", "a1b2c3d4"),
    "app.a1b2c3d4.js",
    "top-level file with extension",
  );
  same(
    fingerprintedName("css/site.css", "12345678"),
    "css/site.12345678.css",
    "nested file with extension",
  );
  same(
    fingerprintedName("app.min.js", "deadbeef"),
    "app.min.deadbeef.js",
    "multi-dot filename",
  );
  same(
    fingerprintedName("dir.v1/LICENSE", "cafebabe"),
    "dir.v1/LICENSE.cafebabe",
    "extensionless file in dotted directory",
  );
  same(normalizeMountPrefix("/"), "", "root prefix");
  same(normalizeMountPrefix("/assets"), "/assets", "plain prefix");
  same(normalizeMountPrefix("/assets/"), "/assets", "trailing slash prefix");
  same(normalizeMountPrefix("assets/"), "/assets", "relative prefix");
});

test("rewriteCssAssetUrls rewrites local url() and @import references and preserves others", () => {
  let hashed = new Map<string, string>();
  hashed.set("images/bg.png", "images/bg.11112222.png");
  hashed.set("fonts/inter.woff2", "fonts/inter.33334444.woff2");
  hashed.set("css/base.css", "css/base.55556666.css");

  const input = [
    `/* comment url("../images/bg.png") stays */`,
    `@import "./base.css";`,
    `@import"./base.css";`,
    `.hero {`,
    `  background: url("../images/bg.png");`,
    `  mask: url('../images/bg.png?v=1#top');`,
    `  icon: url(../images/bg.png);`,
    `  root: url("/images/bg.png");`,
    `  font: url("/assets/fonts/inter.woff2");`,
    `  content: "url(../images/bg.png)";`,
    `  ext1: url("https://example.com/bg.png");`,
    `  ext2: url("data:image/png;base64,AAAA");`,
    `  ext3: url("//cdn.example.com/bg.png");`,
    `  ext4: url("#grad");`,
    `  missing: url("../images/other.png");`,
    `}`,
  ].join("\n");

  const rewritten = rewriteCssAssetUrls(input, "css/app.css", "/assets", hashed);
  const expected = [
    `/* comment url("../images/bg.png") stays */`,
    `@import "/assets/css/base.55556666.css";`,
    `@import"/assets/css/base.55556666.css";`,
    `.hero {`,
    `  background: url("/assets/images/bg.11112222.png");`,
    `  mask: url('/assets/images/bg.11112222.png?v=1#top');`,
    `  icon: url(/assets/images/bg.11112222.png);`,
    `  root: url("/assets/images/bg.11112222.png");`,
    `  font: url("/assets/fonts/inter.33334444.woff2");`,
    `  content: "url(../images/bg.png)";`,
    `  ext1: url("https://example.com/bg.png");`,
    `  ext2: url("data:image/png;base64,AAAA");`,
    `  ext3: url("//cdn.example.com/bg.png");`,
    `  ext4: url("#grad");`,
    `  missing: url("../images/other.png");`,
    `}`,
  ].join("\n");

  same(rewritten, expected, "rewritten CSS");
});

test("fingerprinted static route serves immutable hashed URLs, uncached plain URLs, rewritten CSS, and JSX asset()", () => {
  const dir = freshPkg("fish-fp-assets-");
  makeDir(join(dir, "public", "css"));
  makeDir(join(dir, "public", "images"));
  writeText(join(dir, "public", "app.js"), "console.log('v1');");
  writeText(join(dir, "public", "images", "bg.png"), "PNG-V1");
  writeText(
    join(dir, "public", "css", "base.css"),
    `.bg { background: url("../images/bg.png"); }`,
  );
  writeText(
    join(dir, "public", "css", "app.css"),
    `@import url("./base.css");\n.hero { background: url("../images/bg.png"); }`,
  );
  writeText(
    join(dir, "views.fsh"),
    `export function page(): Html {
  return (
    <html>
      <head>
        <link rel="stylesheet" href={asset("/css/app.css")} />
        <script src={asset("/app.js")}></script>
      </head>
    </html>
  );
}
`,
  );
  writeText(
    join(dir, "main.fsh"),
    `import { page } from "./views.fsh";

function req(path: string, tag: string): Request {
  let r = new Request("http://h/");
  r.path = path;
  if (tag !== "") r.headers.set("if-none-match", tag);
  return r;
}

async function main() {
  let app = new Router();
  app.static("/assets", "public", { embed: true, fingerprint: true });

  const jsUrl = asset("/app.js");
  const jsFull = asset("/assets/app.js");
  const cssUrl = asset("/css/app.css");
  const baseUrl = asset("/css/base.css");
  const bgUrl = asset("/images/bg.png");

  console.log("same-lookup", jsUrl === jsFull);
  console.log("js-url", jsUrl);
  console.log("css-url", cssUrl);
  console.log("base-url", baseUrl);
  console.log("bg-url", bgUrl);
  console.log("jsx", page().toString());

  const fpJs = await app.handle(req(jsUrl, ""));
  console.log("fp-js", fpJs.status, fpJs.headers.get("cache-control") ?? "-", await fpJs.text());

  const plainJs = await app.handle(req("/assets/app.js", ""));
  console.log("plain-js", plainJs.status, plainJs.headers.get("cache-control") ?? "-", await plainJs.text());

  const etag = fpJs.headers.get("etag") ?? "";
  const notMod = await app.handle(req(jsUrl, etag));
  console.log("fp-304", notMod.status, notMod.headers.get("cache-control") ?? "-");

  const fpCss = await app.handle(req(cssUrl, ""));
  const fpCssBody = await fpCss.text();
  console.log("fp-css", fpCss.status, fpCss.headers.get("cache-control") ?? "-", fpCssBody.includes(baseUrl), fpCssBody.includes(bgUrl));

  const plainCss = await app.handle(req("/assets/css/app.css", ""));
  const plainCssBody = await plainCss.text();
  console.log("plain-css", plainCss.status, plainCss.headers.get("cache-control") ?? "-", plainCssBody === fpCssBody);

  const missing = await app.handle(req("/assets/nope.js", ""));
  console.log("missing", missing.status);
}
`,
  );

  // Remove public/ after building to prove all assets (including rewritten CSS) are embedded.
  const out1 = buildAndRun(dir, "main.fsh", true);
  const lines1 = out1.trim().split("\n");
  assert(lines1.includes("same-lookup true"), `same-lookup in:\n${out1}`);

  let jsUrl1 = "";
  let cssUrl1 = "";
  let baseUrl1 = "";
  let bgUrl1 = "";
  for (const line of lines1) {
    if (line.startsWith("js-url ")) jsUrl1 = line.slice(7);
    if (line.startsWith("css-url ")) cssUrl1 = line.slice(8);
    if (line.startsWith("base-url ")) baseUrl1 = line.slice(9);
    if (line.startsWith("bg-url ")) bgUrl1 = line.slice(7);
  }
  assert(
    /^\/assets\/app\.[0-9a-f]{8}\.js$/.test(jsUrl1),
    `js fingerprinted url: ${jsUrl1}`,
  );
  assert(
    /^\/assets\/css\/app\.[0-9a-f]{8}\.css$/.test(cssUrl1),
    `css fingerprinted url: ${cssUrl1}`,
  );
  assert(
    /^\/assets\/css\/base\.[0-9a-f]{8}\.css$/.test(baseUrl1),
    `base css fingerprinted url: ${baseUrl1}`,
  );
  assert(
    /^\/assets\/images\/bg\.[0-9a-f]{8}\.png$/.test(bgUrl1),
    `bg fingerprinted url: ${bgUrl1}`,
  );
  assert(
    lines1.includes(
      `jsx <html><head><link rel="stylesheet" href="${cssUrl1}"><script src="${jsUrl1}"></script></head></html>`,
    ),
    `jsx output in:\n${out1}`,
  );
  assert(
    lines1.includes(
      "fp-js 200 public, max-age=31536000, immutable console.log('v1');",
    ),
    `fp-js in:\n${out1}`,
  );
  assert(
    lines1.includes("plain-js 200 no-cache console.log('v1');"),
    `plain-js in:\n${out1}`,
  );
  assert(
    lines1.includes("fp-304 304 public, max-age=31536000, immutable"),
    `fp-304 in:\n${out1}`,
  );
  assert(
    lines1.includes("fp-css 200 public, max-age=31536000, immutable true true"),
    `fp-css in:\n${out1}`,
  );
  assert(
    lines1.includes("plain-css 200 no-cache true"),
    `plain-css in:\n${out1}`,
  );
  assert(lines1.includes("missing 404"), `missing in:\n${out1}`);

  cleanup(dir);
});

test("changing asset content updates its hash and transitively updates referencing CSS hashes", () => {
  const dir = freshPkg("fish-fp-stability-");
  makeDir(join(dir, "public", "css"));
  makeDir(join(dir, "public", "images"));
  writeText(join(dir, "public", "app.js"), "console.log('v1');");
  writeText(join(dir, "public", "images", "bg.png"), "PNG-V1");
  writeText(
    join(dir, "public", "css", "base.css"),
    `.bg { background: url("../images/bg.png"); }`,
  );
  writeText(
    join(dir, "public", "css", "app.css"),
    `@import url("./base.css");\n.hero { background: url("../images/bg.png"); }`,
  );
  const entry = join(dir, "main.fsh");
  const src = `function main() {
  let app = new Router();
  app.static("/assets", "public", { embed: true, fingerprint: true });
}
`;
  writeText(entry, src);

  function collectAssets(): {
    js: string;
    bg: string;
    base: string;
    appCss: string;
  } {
    let comp = newCompilation(cachedSession());
    let looked: string[] = [];
    let assets = newFingerprintedAssets();
    try {
      let stmts = parse(src, comp.ids);
      lowerStaticEmbeds(comp.ids, stmts, entry, looked, assets);
    } catch (e) {
      if (e instanceof CompileError) assert(false, formatError(e, entry, src));
      else assert(false, e.message);
    }
    return {
      js: assets.exact.get("/assets/app.js") ?? "",
      bg: assets.exact.get("/assets/images/bg.png") ?? "",
      base: assets.exact.get("/assets/css/base.css") ?? "",
      appCss: assets.exact.get("/assets/css/app.css") ?? "",
    };
  }

  const first = collectAssets();
  const again = collectAssets();
  same(again.js, first.js, "stable js hash");
  same(again.bg, first.bg, "stable bg hash");
  same(again.base, first.base, "stable base.css hash");
  same(again.appCss, first.appCss, "stable app.css hash");

  // Mutate app.js and bg.png; CSS files on disk are unchanged, yet their hashes must change
  // because their rewritten url(...) / @import targets changed.
  writeText(join(dir, "public", "app.js"), "console.log('v2');");
  writeText(join(dir, "public", "images", "bg.png"), "PNG-V2-CHANGED");
  const updated = collectAssets();
  assert(updated.js !== first.js, "changing app.js changes its hash");
  assert(updated.bg !== first.bg, "changing bg.png changes its hash");
  assert(
    updated.base !== first.base,
    "changing bg.png changes base.css hash via rewritten url()",
  );
  assert(
    updated.appCss !== first.appCss,
    "changing bg.png changes app.css hash via rewritten @import and url()",
  );

  cleanup(dir);
});

test("unknown asset() paths and invalid fingerprint options fail at compile time", () => {
  const dir = freshPkg("fish-fp-errors-");
  writeText(join(dir, "public", "app.js"), "run();");

  expectCompileError(
    dir,
    "missing_asset.fsh",
    `function main() {
  let app = new Router();
  app.static("/", "public", { embed: true, fingerprint: true });
  console.log(asset("/missing.js"));
}
`,
    "E1112",
    "unknown asset '/missing.js'",
    "missing asset path",
  );

  expectCompileError(
    dir,
    "dynamic_asset.fsh",
    `function main() {
  let app = new Router();
  app.static("/", "public", { embed: true, fingerprint: true });
  const name = "/app.js";
  console.log(asset(name));
}
`,
    "E1112",
    "asset() is resolved while compiling",
    "non-literal asset path",
  );

  expectCompileError(
    dir,
    "fingerprint_without_embed.fsh",
    `function main() {
  let app = new Router();
  app.static("/", "public", { fingerprint: true });
}
`,
    "E1112",
    "'fingerprint: true' requires 'embed: true'",
    "fingerprint without embed",
  );

  expectCompileError(
    dir,
    "fingerprint_non_literal.fsh",
    `function main() {
  const on = true;
  let app = new Router();
  app.static("/", "public", { embed: true, fingerprint: on });
}
`,
    "E1112",
    "'fingerprint' is written in place as true or false",
    "non-literal fingerprint flag",
  );

  cleanup(dir);
});

test("local asset bindings and obj.asset() are not treated as built-in asset(), while unshadowed calls still resolve", () => {
  const dir = freshPkg("fish-fp-shadow-");
  writeText(join(dir, "public", "app.js"), "run();");
  const entry = join(dir, "shadow.fsh");
  const src = `function useParam(asset: (s: string) => string): string {
  return asset("/not-a-file.js");
}

function useLocal(key: string): string {
  const asset = (s: string): string => "local:" + s;
  return asset(key);
}

function useCatch(): string {
  try {
    throw new Error("boom");
  } catch (asset) {
    return asset.message;
  }
}

function main() {
  let app = new Router();
  app.static("/", "public", { embed: true, fingerprint: true });
  const helper = { asset: (s: string): string => "method:" + s };
  const resolved = asset("/app.js");
  console.log(resolved, useParam((s) => s), useLocal("x"), useCatch(), helper.asset("y"));
}
`;
  writeText(entry, src);
  try {
    analyze(cachedSession(), src, entry);
  } catch (e) {
    if (e instanceof CompileError)
      assert(false, formatError(e, entry, src));
    else assert(false, e.message);
  }
  cleanup(dir);
});

test("cyclic CSS @import terminates cleanly and ambiguous short asset() paths fail with E1112", () => {
  const dir = freshPkg("fish-fp-cycle-ambig-");
  writeText(
    join(dir, "fish.toml"),
    `[package]
name = "assets-demo"
version = "0.1.0"
entry = "main.fsh"

[comptime]
reads = ["public/**", "other/**"]
`,
  );
  makeDir(join(dir, "public", "css"));
  makeDir(join(dir, "other"));
  writeText(join(dir, "public", "app.js"), "one();");
  writeText(join(dir, "other", "app.js"), "two();");
  writeText(join(dir, "public", "css", "a.css"), `@import "./b.css";\n.a { color: red; }`);
  writeText(join(dir, "public", "css", "b.css"), `@import "./a.css";\n.b { color: blue; }`);

  // Cyclic CSS @import must terminate without infinite recursion.
  const cycleEntry = join(dir, "cycle.fsh");
  const cycleSrc = `function main() {
  let app = new Router();
  app.static("/assets", "public", { embed: true, fingerprint: true });
  console.log(asset("/css/a.css"), asset("/css/b.css"));
}
`;
  writeText(cycleEntry, cycleSrc);
  try {
    analyze(cachedSession(), cycleSrc, cycleEntry);
  } catch (e) {
    if (e instanceof CompileError)
      assert(false, formatError(e, cycleEntry, cycleSrc));
    else assert(false, e.message);
  }

  // Ambiguous short path across two fingerprinted mounts must fail with E1112.
  expectCompileError(
    dir,
    "ambiguous.fsh",
    `function main() {
  let app = new Router();
  app.static("/a", "public", { embed: true, fingerprint: true });
  app.static("/b", "other", { embed: true, fingerprint: true });
  console.log(asset("/app.js"));
}
`,
    "E1112",
    "ambiguous asset '/app.js'",
    "ambiguous short asset path",
  );

  cleanup(dir);
});
