// Writes the language reference under docs/reference/: a page per feature from the programs
// scripts/referencepages.fsh lists, and the contents page. tests/unit/reference.fsh fails when a
// page there isn't what this writes, so run this after changing a program a page shows.
//   fishc run scripts/reference.fsh
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { PAGES, indexText, pageText } from "./referencepages.fsh";

function main(): void throws IoError {
  const root = join(import.meta.dir, "..");
  const dir = join(root, "docs", "reference");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "README.md"), indexText());
  for (const p of PAGES)
    writeFileSync(join(dir, `${p.slug}.md`), pageText(p, root));
  console.log(`wrote ${PAGES.length + 1} pages to docs/reference`);
}
