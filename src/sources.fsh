import { lstatSync, readdirSync } from "std:fs";
import { join, relative, sep } from "std:path";
import { covers } from "./reads.fsh";

// Every TypeScript file under `dir`, skipping dependencies, hidden directories, declarations and
// symbolic links (which may loop, or count a file twice); an entry that can't be read is skipped.
// The TypeScript files under `dir`, outside node_modules and dot-directories; with `fish`, its Fish
// files too, as the compiler's own source is read when a ranking is compared with it. A file or
// directory the `exclude` globs cover, relative to `root`, is left out.
export function sources(
  dir: string,
  fish: boolean = false,
  exclude: string[] = [],
  root: string = dir,
): string[] {
  let found: string[] = [];
  let names: string[] = [];
  try {
    names = readdirSync(dir);
  } catch (_e) {
    return found;
  }
  for (const name of names) {
    const path = join(dir, name);
    let directory = false;
    let file = false;
    try {
      const entry = lstatSync(path);
      directory = entry.isDirectory();
      file = entry.isFile();
    } catch (_e) {
      continue;
    }
    if (
      exclude.length > 0 &&
      covers(exclude, relative(root, path).split(sep).join("/"))
    )
      continue;
    if (directory) {
      if (name !== "node_modules" && !name.startsWith("."))
        for (const p of sources(path, fish, exclude.clone(), root))
          found.push(p);
    } else if (
      file &&
      /\.(ts|tsx|mts)$/.test(name) &&
      !/\.d\.(ts|mts)$/.test(name)
    )
      found.push(path);
    else if (fish && file && name.endsWith(".fsh")) found.push(path);
  }
  return found;
}
