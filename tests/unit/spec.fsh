// The specification under docs/spec/ links each rule to the golden programs tagged with it, as
// scripts/speclinks.fsh writes them, and every rule has a normative program checking it.
import { join } from "std:path";
import {
  allTags,
  chaptersIn,
  failedIn,
  linked,
  problems,
  scores,
  tagsOf,
  type Chapter,
  type Tag,
} from "../../scripts/specpages.fsh";
import { read, root, same } from "./support.fsh";

test("each chapter of docs/spec lists the programs tagged with its rules, and nothing is untagged", () => {
  let tags: Tag[] = [];
  let chapters: Chapter[] = [];
  try {
    tags = allTags(join(root(), "tests", "programs"));
    chapters = chaptersIn(join(root(), "docs", "spec"));
  } catch (e) {
    assert(false, e.message);
  }
  assert(chapters.length > 0, "docs/spec has no chapters");
  for (const c of chapters)
    same(
      c.text,
      linked(c.text, tags),
      `docs/spec/${c.slug}.md; run \`fishc run scripts/speclinks.fsh\``,
    );
  same(
    problems(chapters, tags).join("\n"),
    "",
    "what is wrong between docs/spec and the `// spec:` lines",
  );
  assert(
    read(join(root(), "docs", "spec", "README.md")).includes("normative"),
    "docs/spec/README.md says what normative means",
  );
});

test("a tag is named as the golden runner names its program", () => {
  const src =
    "// case: a\n// spec: memory.move normative\nfunction main() {}\n// case: b\n// spec: memory.copy implementation\n";
  const tags = tagsOf("move.fsh", src);
  same(
    tags.map((t) => `${t.rule} ${t.kind} ${t.name} ${t.file}`).join("|"),
    "memory.move normative move.fsh > a move.fsh|memory.copy implementation move.fsh > b move.fsh",
    "cases of a file",
  );
  same(
    tagsOf("dir", "// spec: memory.move normative\n")
      .map((t) => `${t.name} ${t.file}`)
      .join("|"),
    "dir dir/main.fsh",
    "a directory's main.fsh",
  );
});

test("links are written at the end of each rule's text, replacing the old ones", () => {
  const tags: Tag[] = [
    { rule: "m.a", kind: "normative", name: "f.fsh > x", file: "f.fsh" },
    { rule: "m.a", kind: "implementation", name: "g", file: "g/main.fsh" },
  ];
  const chapter = "# M\n\nIntro.\n\n### m.a\n\nRule a.\n\n### m.b\n\nRule b.\n";
  const once = linked(chapter, tags);
  same(
    once,
    "# M\n\nIntro.\n\n### m.a\n\nRule a.\n\n<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->\nNormative: [f.fsh > x](../../tests/programs/f.fsh).\nImplementation-specific: [g](../../tests/programs/g/main.fsh).\n<!-- /programs -->\n\n### m.b\n\nRule b.\n\n<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->\nNo program checks this rule yet.\n<!-- /programs -->\n",
    "the first write",
  );
  same(linked(once, tags), once, "written again, unchanged");
});

test("a tag naming no rule, a bad kind and a rule with no normative program are problems", () => {
  const chapters: Chapter[] = [
    { slug: "m", text: "### m.a\n### m.b\n### x.c\n" },
  ];
  const tags: Tag[] = [
    { rule: "m.a", kind: "normative", name: "p", file: "p.fsh" },
    { rule: "m.z", kind: "normative", name: "q", file: "q.fsh" },
    { rule: "m.b", kind: "sometimes", name: "r", file: "r.fsh" },
  ];
  same(
    problems(chapters, tags).join("\n"),
    "docs/spec/m.md: the rule 'x.c' should start with 'm.'\nq: '// spec: m.z' names no rule in docs/spec\nr: '// spec: m.b' should end with 'normative' or 'implementation', not 'sometimes'\nthe rule 'm.b' has no normative program\nthe rule 'x.c' has no normative program",
    "the problems",
  );
});

test("a run's failures are scored per chapter and kind", () => {
  const failed = failedIn(
    "fail move.fsh > a\nexpected exit 0\n\npass b, on a second run alone\n1 pass, 1 fail, 2 programs in 3s\n",
  );
  same(failed.join("|"), "move.fsh > a", "the failed programs");
  const tags: Tag[] = [
    {
      rule: "memory.a",
      kind: "normative",
      name: "move.fsh > a",
      file: "move.fsh",
    },
    { rule: "memory.b", kind: "normative", name: "b", file: "b.fsh" },
    { rule: "errors.c", kind: "implementation", name: "b", file: "b.fsh" },
  ];
  same(
    scores(tags, failed)
      .map(
        (s) =>
          `${s.chapter} ${s.normative.passed}/${s.normative.total} ${s.implementation.passed}/${s.implementation.total}`,
      )
      .join("|"),
    "memory 1/2 0/0|errors 0/0 1/1",
    "the scores",
  );
});
