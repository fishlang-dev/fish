// Writes under each rule of the specification in docs/spec/ the golden programs tagged with it,
// then lists what is wrong between the two. tests/unit/spec.fsh fails when a chapter isn't what
// this writes, so run it after adding or moving a `// spec:` line.
//   fishc run scripts/speclinks.fsh
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { allTags, chaptersIn, linked, problems } from "./specpages.fsh";

function main(): void throws IoError {
  const root = join(import.meta.dir, "..");
  const dir = join(root, "docs", "spec");
  const tags = allTags(join(root, "tests", "programs"));
  const chapters = chaptersIn(dir);
  for (const c of chapters)
    writeFileSync(join(dir, `${c.slug}.md`), linked(c.text, tags));
  console.log(
    `linked ${tags.length} tagged programs into ${chapters.length} chapters of docs/spec`,
  );
  const wrong = problems(chapters, tags);
  for (const w of wrong) console.error(w);
  if (wrong.length > 0) process.exit(1);
}
