// `fishc site`: the program it writes for a site, what it refuses as a site, and a site built.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { notSite, siteFingerprint, siteProgram } from "../../src/site.fsh";
import { fishc, ran, removed, same, scratch } from "./support.fsh";

test("the site's program imports its layout and std:site", () => {
  const program = siteProgram("../../site/layout.fsh");
  assert(
    program.includes('import { layout } from "../../site/layout.fsh";'),
    program,
  );
  assert(
    program.includes('import { buildSite, serveSite } from "std:site";'),
    program,
  );
});

test("a directory without a layout or pages isn't a site", () => {
  const dir = scratch("fish-site-");
  try {
    same(
      notSite(join(dir, "none")) ?? "",
      `'${join(dir, "none")}' isn't a directory`,
      "missing",
    );
    assert((notSite(dir) ?? "").includes("has no layout.fsh"), "no layout");
    writeFileSync(join(dir, "layout.fsh"), "");
    assert((notSite(dir) ?? "").includes("has no pages directory"), "no pages");
    mkdirSync(join(dir, "pages"));
    assert(notSite(dir) === undefined, "a site");
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
});

test("the fingerprint changes with a file and leaves out the output and hidden files", () => {
  const dir = scratch("fish-site-");
  try {
    mkdirSync(join(dir, "pages"));
    mkdirSync(join(dir, "dist"));
    writeFileSync(join(dir, "pages", "a.md"), "a");
    const before = siteFingerprint(dir, join(dir, "dist"));
    writeFileSync(join(dir, "dist", "index.html"), "x");
    writeFileSync(join(dir, ".hidden"), "x");
    same(
      siteFingerprint(dir, join(dir, "dist")),
      before,
      "output and hidden files",
    );
    writeFileSync(join(dir, "pages", "b.md"), "b");
    assert(siteFingerprint(dir, join(dir, "dist")) !== before, "a new page");
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
});

test(
  "fishc site build renders the pages through the layout, and refuses what isn't a site",
  () => {
    const dir = scratch("fish-site-");
    try {
      mkdirSync(join(dir, "pages"));
      writeFileSync(
        join(dir, "layout.fsh"),
        'import type { Page } from "std:site";\nexport function layout(page: Page): Html {\n  return <html><body><h1>{page.title}</h1>{page.content}</body></html>;\n}\n',
      );
      writeFileSync(
        join(dir, "pages", "index.md"),
        "---\ntitle: Home\n---\nHi\n",
      );
      ran(
        fishc(dir, ["site", "build"]),
        0,
        "wrote 1 page to dist\n",
        "",
        "building",
      );
      same(
        readFileSync(join(dir, "dist", "index.html"), "utf8"),
        "<!DOCTYPE html><html><body><h1>Home</h1><p>Hi</p>\n</body></html>",
        "the page",
      );
      ran(
        fishc(dir, ["site", "build", ".", "-o", "out"]),
        0,
        "wrote 1 page to out\n",
        "",
        "building to -o",
      );
      assert(existsSync(join(dir, "out", "index.html")), "-o");
      ran(
        fishc(dir, ["site", "build", "pages"]),
        2,
        "",
        `fishc site: 'pages' has no layout.fsh; a site's layout.fsh exports 'layout(page: Page): Html', with Page from std:site\n`,
        "not a site",
      );
      const usage = fishc(dir, ["site", "deploy"]);
      assert(
        usage.code === 2 &&
          usage.err.includes("fishc site build [<dir>] [-o <out>]"),
        `usage:\n${usage.err}`,
      );
    } catch (e) {
      assert(false, e.message);
    }
    removed(dir);
  },
  { timeout: 300_000 },
);
