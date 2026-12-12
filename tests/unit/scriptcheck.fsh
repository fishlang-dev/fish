// Every script in scripts/, and src/astgen.fsh, checked by the fishc FISHC names, so a compiler
// change that breaks a rarely run script fails the suite rather than the script's next run.
import { readdirSync } from "std:fs";
import { join } from "std:path";
import { fishc, read, root } from "./support.fsh";

function hasMain(source: string): boolean {
  return /^(export )?(async )?function main\(/m.test(source);
}

// The scripts' file names, sorted.
function scriptNames(dir: string): string[] {
  try {
    let names = readdirSync(dir).filter((n) => n.endsWith(".fsh"));
    names.sort();
    return names;
  } catch (e) {
    assert(false, `can't list ${dir}: ${e.message}`);
    return [];
  }
}

test(
  "every script checks, a module without main through a script importing it",
  () => {
    const dir = join(root(), "scripts");
    const names = scriptNames(dir);
    let sources = new Map<string, string>();
    for (const n of names) sources.set(n, read(join(dir, n)));
    let entries: string[] = ["src/astgen.fsh"];
    let orphans: string[] = [];
    for (const n of names) {
      if (hasMain(sources.get(n) ?? "")) {
        entries.push(`scripts/${n}`);
        continue;
      }
      let imported = false;
      for (const [other, source] of sources)
        if (other !== n && source.includes(`"./${n}"`)) imported = true;
      if (!imported) orphans.push(`scripts/${n}`);
    }
    assert(
      orphans.length === 0,
      `these scripts have no main() and no other script imports them, so nothing checks them: ${orphans.join(", ")}`,
    );
    let failed: string[] = [];
    for (const file of entries) {
      const got = fishc(root(), ["check", file]);
      if (got.code !== 0)
        failed.push(`${file} (exit ${got.code}):\n${got.out}${got.err}`);
    }
    assert(
      failed.length === 0,
      `'fishc check' fails on ${failed.length} script(s):\n${failed.join("\n")}`,
    );
  },
  { timeout: 1_200_000 },
);
