// Static sites, imported as std:site, as `fishc site` builds and serves them: each Markdown page
// under a site's pages/ rendered through its layout into HTML, and its public/ copied as it is.
import {
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSyncText,
  writeFileSync,
} from "std:fs";
import { basename, dirname, join } from "std:path";
import { readFileText } from "std:fs/promises";
import { renderMarkdown, type Heading } from "std:markdown";

// One page as its layout sees it: its file under pages/, the path it is served at, its title, its
// front matter, its headings for a table of contents, and its Markdown rendered.
export type Page = {
  source: string;
  url: string;
  title: string;
  meta: Map<string, string>;
  content: Html;
  headings: Heading[];
};

// A page's front matter, its `key: value` lines between `---` lines at the top, and the Markdown
// after them.
export type FrontMatter = { meta: Map<string, string>; body: string };

export type SiteOptions = {
  root: string;
  out: string;
  layout: (page: Page) => Html;
  reload?: boolean;
  headingIds?: boolean;
  headingAnchors?: boolean;
  highlight?: boolean;
  islandsScript?: string;
};

// Returns whether `url` has a safe scheme for `<script src="...">`, stripping ASCII
// control and whitespace characters (<= 0x20) before checking.
function isSafeSiteScriptUrl(url: string): boolean {
  let normalized = "";
  for (let i: usize = 0; i < url.length; i++) {
    const code = url.charCodeAt(i);
    if (code > 0x20) normalized = normalized + url.slice(i as i64, (i + 1) as i64);
  }
  const lower = normalized.toLowerCase();
  return (
    lower !== "" &&
    !lower.startsWith("javascript:") &&
    !lower.startsWith("vbscript:") &&
    !lower.startsWith("data:")
  );
}

// Emits a `<script type="module" src="...">` tag to hydrate `<fish-island>` markers on the page,
// returning empty Html if the URL uses an unsafe scheme (`javascript:`, `vbscript:`, `data:`).
export function islandScriptTag(src: string): Html {
  if (!isSafeSiteScriptUrl(src)) return Html.raw("");
  const safe = src
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
  return Html.raw('<script type="module" src="' + safe + '"></script>');
}

// What `fishc site serve` puts in each page: it asks for the build number twice a second and
// reloads the page when the number changes.
const RELOAD =
  '<script>(function(){var v=null;setInterval(function(){fetch("/_site/version",{cache:"no-store"}).then(function(r){return r.text();}).then(function(t){if(v!==null&&t!==v)location.reload();v=t;}).catch(function(){});},500);})();</script>';

export function frontMatter(text: string): FrontMatter {
  let meta = new Map<string, string>();
  const t = text.replaceAll("\r\n", "\n");
  if (!t.startsWith("---\n")) return { meta, body: t };
  // The closing line may be the file's last, with no newline after it.
  let end = t.indexOf("\n---\n", 3);
  let after = end + 5;
  if (end < 0 && t.endsWith("\n---")) {
    end = (t.length as i64) - 4;
    after = t.length as i64;
  }
  if (end < 0) return { meta, body: t };
  for (const line of t.slice(4, end).split("\n")) {
    const colon = line.indexOf(":");
    if (colon <= 0) continue;
    let value = line.slice(colon + 1).trim();
    if (
      value.length >= 2 &&
      ((value.startsWith('"') && value.endsWith('"')) ||
        (value.startsWith("'") && value.endsWith("'")))
    )
      value = value.slice(1, -1);
    meta.set(line.slice(0, colon).trim(), value);
  }
  return { meta, body: t.slice(after) };
}

// A page's title: its front matter's, else its first `# ` heading's, else its file's name.
export function pageTitle(
  meta: Ref<Map<string, string>>,
  body: string,
  source: string,
): string {
  const given = meta.get("title");
  if (given !== undefined) return given;
  for (const line of body.split("\n"))
    if (line.startsWith("# ")) return line.slice(2).trim();
  return basename(source, ".md");
}

// Where a page under pages/ is served: `a/b.md` at `/a/b/` and `a/index.md` at `/a/`, each written
// as that directory's index.html, so any static host serves it.
export function pageUrl(source: string): string {
  let dir = source.slice(0, -3);
  if (dir === "index") dir = "";
  else if (dir.endsWith("/index")) dir = dir.slice(0, -6);
  return dir === "" ? "/" : "/" + dir + "/";
}

// Writes every page and copies public/, giving how many pages it wrote.
export function buildSite(options: SiteOptions): i64 throws IoError {
  const pages = join(options.root, "pages");
  const pub = join(options.root, "public");
  mkdirSync(options.out, { recursive: true });
  if (existsSync(pub)) cpSync(pub, options.out, { recursive: true });
  let sources: string[] = [];
  for (const f of readdirSync(pages, { recursive: true }))
    if (f.endsWith(".md")) sources.push(f);
  sources.sort();
  for (const source of sources) {
    const parsed = frontMatter(readFileSyncText(join(pages, source)));
    const url = pageUrl(source);
    const title = pageTitle(parsed.meta, parsed.body.clone(), source.clone());
    const rendered = renderMarkdown(parsed.body, {
      html: true,
      headingIds: options.headingIds !== false,
      headingAnchors: options.headingAnchors === true,
      highlight: options.highlight !== false,
    });
    const content = Html.raw(rendered.html);
    const page: Page = {
      source: source.clone(),
      url: url.clone(),
      title,
      meta: parsed.meta,
      content,
      headings: rendered.headings,
    };
    let html = options.layout(page).toString();
    if (!html.startsWith("<!")) html = "<!DOCTYPE html>" + html;
    if (
      options.islandsScript !== undefined &&
      options.islandsScript !== "" &&
      html.includes("<fish-island")
    ) {
      const tag = islandScriptTag(options.islandsScript!).toString();
      if (tag !== "") {
        const close = html.lastIndexOf("</body>");
        html =
          close < 0
            ? html + tag
            : html.slice(0, close) + tag + html.slice(close);
      }
    }
    if (options.reload === true) {
      const close = html.lastIndexOf("</body>");
      html =
        close < 0
          ? html + RELOAD
          : html.slice(0, close) + RELOAD + html.slice(close);
    }
    const file = join(options.out, url.slice(1), "index.html");
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, html);
  }
  return sources.length as i64;
}

// Serves the built site at `out` on localhost, and at /_site/version the text of the file
// `version`, which `fishc site serve` rewrites after each build.
export async function serveSite(
  out: string,
  port: i64,
  version: string,
): Promise<void> throws IoError {
  let app = new Router();
  app.get("/_site/version", async (_req: Request) => {
    let headers = new Headers();
    headers.set("cache-control", "no-store");
    let current = "0";
    try {
      current = await readFileText(version.clone());
    } catch (_e) {
      // No build has finished yet.
    }
    return new Response(current, { headers });
  });
  app.static("/", out.clone());
  const shown = out.clone();
  const server = await serve(
    {
      port,
      hostname: "127.0.0.1",
      onListen: (info: ServeInfo) => {
        console.log(
          "serving " +
            shown +
            " at http://localhost:" +
            String(info.port) +
            "/",
        );
      },
    },
    app.handler(),
  );
  await server.finished;
}
