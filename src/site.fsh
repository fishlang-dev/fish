// `fishc site`: a site's pages rendered through its layout by a program fishc writes under its cache,
// which imports the layout and std:site, is built as a script and kept until a source changes.
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { join, relative, resolve } from "std:path";
import { spawn, spawnSync, type ChildProcess } from "std:child_process";
import { sha256 } from "./scripts.fsh";
import { cacheDir } from "./target.fsh";
import { listening, received, stop } from "./watch.fsh";

// How often `fishc site serve` looks at the site's files for a change.
const POLL_MS = 250;

// The program that builds or serves the site whose layout `layout` names, relative to the program.
// `build <root> <out>` writes the site, `dev <root> <out>` writes it with the reload script, and
// `serve <out> <port> <version>` serves it.
export function siteProgram(layout: string): string {
  return `import { buildSite, serveSite } from "std:site";
import { layout } from ${JSON.stringify(layout)};

function build(): i64 throws IoError {
  return buildSite({ root: process.argv[3], out: process.argv[4], layout: layout, reload: process.argv[2] === "dev" });
}

async function main(): Promise<void> throws IoError {
  if (process.argv.length < 5) {
    console.error("usage: <build | dev> <root> <out>, or serve <out> <port> <version>");
    process.exit(2);
  }
  if (process.argv[2] === "serve") {
    await serveSite(process.argv[3], parseInt(process.argv[4]) ?? 0, process.argv[5]);
    return;
  }
  const pages = await spawnBlocking(() => build());
  console.log("wrote " + String(pages) + (pages === 1 ? " page" : " pages") + " to " + process.argv[4]);
}
`;
}

// The site's directory in fishc's cache, by the site's real path, holding its program and version.
/** @throws {IoError} */
export function siteDir(root: string): string {
  return join(cacheDir(), "site", sha256(realpathSync(root)).slice(0, 16));
}

// What is wrong with `root` as a site, or undefined when it has a layout and pages.
/** @throws {IoError} */
export function notSite(root: string): string | undefined {
  if (!existsSync(root) || !statSync(root).isDirectory())
    return `'${root}' isn't a directory`;
  if (!existsSync(join(root, "layout.fsh")))
    return `'${root}' has no layout.fsh; a site's layout.fsh exports 'layout(page: Page): Html', with Page from std:site`;
  if (
    !existsSync(join(root, "pages")) ||
    !statSync(join(root, "pages")).isDirectory()
  )
    return `'${root}' has no pages directory; a site's pages are the Markdown files under pages/`;
  return undefined;
}

// Writes the site's program, if it isn't written already, giving its path.
/** @throws {IoError} */
export function writeSiteProgram(root: string): string {
  const dir = siteDir(root);
  mkdirSync(dir, { recursive: true });
  let layout = relative(dir, join(realpathSync(root), "layout.fsh"));
  if (!layout.startsWith(".")) layout = `./${layout}`;
  const script = join(dir, "site.fsh");
  const text = siteProgram(layout);
  if (!existsSync(script) || readFileSync(script, "utf8") !== text)
    writeFileSync(script, text);
  return script;
}

// Each file under `root` with its size and modification time, one per line, leaving out `out` and
// hidden files, so any edit, new file or removal changes it.
// ponytail: polls the whole site, fine for sites of thousands of files; watch directories past that
/** @throws {IoError} */
export function siteFingerprint(root: string, out: string): string {
  let lines: string[] = [];
  listed(resolve(root), resolve(out), lines);
  lines.sort();
  return lines.join("\n");
}

/** @throws {IoError} */
function listed(dir: string, skip: string, lines: Mut<string[]>): void {
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (name.startsWith(".") || path === skip) continue;
    try {
      const s = statSync(path);
      if (s.isDirectory()) listed(path, skip, lines);
      else if (s.isFile()) lines.push(`${path}\t${s.size}\t${s.mtimeMs}`);
    } catch (_e) {
      // Removed while listing: the next poll sees it gone.
    }
  }
}

// Runs the site's program with `args`, giving whether it exited cleanly.
function ran(binary: string, args: string[]): boolean {
  const done = spawnSync(binary, args, {
    stdio: "inherit",
  });
  return done.status === 0;
}

// Builds the site's program with `build`, which gives its binary or undefined when it doesn't
// build, and writes the site in `mode`, giving the binary, or undefined when either fails.
/** @throws {IoError} */
export function buildSiteOnce(
  root: string,
  out: string,
  mode: string,
  build: (script: string) => string | undefined,
): string | undefined {
  const binary = build(writeSiteProgram(root));
  if (binary === undefined) return undefined;
  return ran(binary!, [mode, root, out]) ? binary : undefined;
}

// `fishc site serve`: builds the site with the reload script, serves it, and rebuilds whenever a
// file under the site changes, bumping the version the pages poll so they reload, until a signal.
// Single-command site watcher; polls and rebuilds sequentially.
@allow("blocking")
/** @throws {IoError} */
export async function watchSite(
  root: string,
  out: string,
  port: string,
  build: (script: string) => string | undefined,
): Promise<never> {
  const s = listening();
  const version = join(siteDir(root), "version");
  let count = 0;
  let server: ChildProcess | undefined = undefined;
  let seen = "";
  while (received(s) === 0) {
    const now = siteFingerprint(root, out);
    if (now !== seen) {
      seen = now;
      const binary = buildSiteOnce(root, out, "dev", build.clone());
      if (binary !== undefined) {
        count += 1;
        writeFileSync(version, String(count));
        if (server === undefined)
          server = spawn(binary!, ["serve", out, port, version], {
            stdio: ["inherit", "inherit", "inherit"],
          });
      } else {
        console.error("fishc site: waiting for changes");
      }
    }
    await sleep(POLL_MS);
  }
  if (server !== undefined) await stop(server!);
  return process.exit(s.interrupt.aborted ? 130 : 143);
}
