// The language reference under docs/reference/ is what scripts/reference.fsh writes from the
// programs it shows, so a page can't disagree with the program and output the goldens check.
import { readdirSync } from "std:fs";
import { join } from "std:path";
import {
  PAGES,
  caseLines,
  exampleText,
  indexText,
  pageText,
  type Example,
} from "../../scripts/referencepages.fsh";
import { read, root, same } from "./support.fsh";

test("each reference page is what scripts/reference.fsh writes", () => {
  const dir = join(root(), "docs", "reference");
  same(
    read(join(dir, "README.md")),
    indexText(),
    "docs/reference/README.md; run `fishc run scripts/reference.fsh`",
  );
  for (const p of PAGES) {
    let want = "";
    try {
      want = pageText(p, root());
    } catch (e) {
      assert(false, e.message);
    }
    same(
      read(join(dir, `${p.slug}.md`)),
      want,
      `docs/reference/${p.slug}.md; run \`fishc run scripts/reference.fsh\``,
    );
  }
});

test("every page and example the reference lists exists, and no page is left over", () => {
  let names: string[] = [];
  try {
    for (const name of readdirSync(join(root(), "docs", "reference")))
      names.push(name);
  } catch (e) {
    assert(false, e.message);
  }
  names.sort();
  let want = ["README.md"];
  for (const p of PAGES) want.push(`${p.slug}.md`);
  want.sort();
  same(names.join(" "), want.join(" "), "the files in docs/reference");
  for (const p of PAGES) {
    for (const e of p.examples) {
      const src = read(join(root(), "tests", "programs", e.file));
      assert(
        caseLines(src, e.name).length > 0,
        `${p.slug}: tests/programs/${e.file} has no case '${e.name ?? ""}'`,
      );
    }
  }
});

test("an example shows its program without directives, then what it is checked to give", () => {
  const src =
    "// case: a\n// expect: no\n// case: b\n// The case's comment.\nfunction main() {\n  print(1) // expect: 1\n}\n// expect: 2\n";
  const b: Example = { file: "f.fsh", name: "b", note: "Why." };
  same(
    exampleText(b, src),
    "### b\n\nWhy.\n\n```ts\n// The case's comment.\nfunction main() {\n  print(1) // expect: 1\n}\n```\n\nIt prints:\n\n```text\n1\n2\n```\n\nChecked as `f.fsh > b` in [tests/programs/f.fsh](../../tests/programs/f.fsh).\n",
    "a case that prints",
  );
  const e: Example = { file: "e.fsh", note: "Bad." };
  same(
    exampleText(e, "function main() { x }\n// error: unknown name 'x'\n"),
    "### e\n\nBad.\n\n```ts\nfunction main() { x }\n```\n\nIt fails to compile with:\n\n```text\nunknown name 'x'\n```\n\nChecked as `e.fsh` in [tests/programs/e.fsh](../../tests/programs/e.fsh).\n",
    "a whole file that fails to compile",
  );
});
