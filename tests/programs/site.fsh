// case: site_front_matter
// expect: Hello quoted - 2 "# Body\n"
// expect: x ""
// expect: 0 "---\nno end\n"
// expect: / /about/ /blog/post/ /blog/
// expect: Given | Heading | notes
// Front matter is the `key: value` lines between `---` lines at the top, quotes around a value
// dropped; a page is served at its path's directory, and titled by its front matter, its first
// heading, or its file's name.
import { frontMatter, pageTitle, pageUrl } from "std:site";
function main() {
  const a = frontMatter("---\r\ntitle: Hello\r\nnote: \"quoted\"\r\nbad line\r\n---\r\n# Body\r\n");
  console.log(a.meta.get("title") ?? "-", a.meta.get("note") ?? "-", "-", a.meta.size, JSON.stringify(a.body));
  const b = frontMatter("---\ntitle: x\n---");
  console.log(b.meta.get("title") ?? "-", JSON.stringify(b.body));
  const c = frontMatter("---\nno end\n");
  console.log(c.meta.size, JSON.stringify(c.body));
  console.log(pageUrl("index.md"), pageUrl("about.md"), pageUrl("blog/post.md"), pageUrl("blog/index.md"));
  let given = new Map<string, string>();
  given.set("title", "Given");
  const none = new Map<string, string>();
  console.log(pageTitle(given, "# Heading", "a.md"), "|", pageTitle(none, "text\n# Heading \n", "a.md"), "|", pageTitle(none, "text", "blog/notes.md"));
}

// case: site_build
// expect: 2 pages
// expect: <!DOCTYPE html><html><head><title>Home</title></head><body><h1 id="welcome">Welcome</h1>
// expect: <p>Hi <em>there</em> <b>raw</b></p>
// expect: <footer>/ Ann</footer></body></html>
// expect: <!DOCTYPE html><html><head><title>First</title></head><body><h1 id="first">First</h1>
// expect: <footer>/blog/first/ anon</footer><script>
// expect: true
// expect: body{}
// Each page is rendered through the layout with raw HTML kept, written as its directory's
// index.html, public/ copied beside them; with reload, the script goes before </body>.
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { buildSite, type Page } from "std:site";
function layout(page: Page): Html {
  return <html><head><title>{page.title}</title></head><body>{page.content}<footer>{page.url} {page.meta.get("author") ?? "anon"}</footer></body></html>;
}
function main() {
  try {
    const dir = mkdtempSync("/tmp/fish-site-");
    mkdirSync(dir + "/pages/blog", { recursive: true });
    mkdirSync(dir + "/public");
    writeFileSync(dir + "/pages/index.md", "---\ntitle: Home\nauthor: Ann\n---\n# Welcome\n\nHi *there* <b>raw</b>\n");
    writeFileSync(dir + "/pages/blog/first.md", "# First\n");
    writeFileSync(dir + "/pages/notes.txt", "not a page");
    writeFileSync(dir + "/public/style.css", "body{}\n");
    const n = buildSite({ root: dir, out: dir + "/dist", layout: layout });
    console.log(n, "pages");
    console.log(readFileSync(dir + "/dist/index.html", "utf8"));
    buildSite({ root: dir, out: dir + "/live", layout: layout, reload: true });
    const live = readFileSync(dir + "/live/blog/first/index.html", "utf8");
    console.log(live.slice(0, live.indexOf("<script>") + 8));
    console.log(live.endsWith("</script></body></html>"));
    process.stdout.write(readFileSync(dir + "/dist/style.css", "utf8"));
    rmSync(dir, { recursive: true });
  } catch (e) {
    console.log("error", e.message);
  }
}
