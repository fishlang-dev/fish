// The pinned portability corpus read by scripts/pinned.fsh: which pins are refused, picking repos by
// name, and the record of a release's ranking. In process, importing only the script.
import {
  checkoutOf,
  picked,
  readCorpus,
  recordText,
  versionOf,
  type Corpus,
  type Graded,
  type Pin,
} from "../../scripts/pinned.fsh";

const SHA = "f2d18687692ee6300620f80f392f9eaea2c1ab29";

function listed(
  name: string,
  url: string,
  commit: string,
  dir: string,
): string {
  return JSON.stringify({ repos: [{ name, url, commit, dir }] });
}

function refused(text: string): string {
  try {
    readCorpus(text);
  } catch (e) {
    return (e as { message: string }).message;
  }
  return "";
}

function corpus(): Corpus {
  try {
    return readCorpus(
      JSON.stringify({
        repos: [
          {
            name: "hono",
            url: "https://github.com/honojs/hono",
            commit: SHA,
            dir: "src",
          },
          {
            name: "zod",
            url: "https://github.com/colinhacks/zod",
            commit: SHA,
            dir: "packages/zod/src",
          },
        ],
      }),
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  return { repos: [] };
}

test("a corpus with good pins is read in order", () => {
  const c = corpus();
  assert(
    c.repos.length === 2 &&
      c.repos[0]!.name === "hono" &&
      c.repos[1]!.dir === "packages/zod/src",
    "both repos, in order",
  );
  assert(
    checkoutOf(c.repos[0]!) === "hono-f2d18687692e",
    "a checkout is named by the repo and its commit",
  );
});

test("a pin that can't be used is refused, naming what is wrong", () => {
  assert(
    refused(listed("Hono", "https://x", SHA, "src")).includes(
      "isn't a repo name",
    ),
    "an uppercase name",
  );
  assert(
    refused(listed("a/b", "https://x", SHA, "src")).includes(
      "isn't a repo name",
    ),
    "a name with a slash",
  );
  assert(
    refused(listed("hono", "http://x", SHA, "src")).includes("isn't https"),
    "a plain http url",
  );
  assert(
    refused(listed("hono", "https://x", "main", "src")).includes(
      "isn't a full sha",
    ),
    "a branch for a commit",
  );
  assert(
    refused(listed("hono", "https://x", SHA.slice(0, 12), "src")).includes(
      "isn't a full sha",
    ),
    "a short sha",
  );
  assert(
    refused(listed("hono", "https://x", SHA, "../src")).includes(
      "isn't a path inside",
    ),
    "a dir leaving the checkout",
  );
  assert(
    refused(listed("hono", "https://x", SHA, "/src")).includes(
      "isn't a path inside",
    ),
    "an absolute dir",
  );
  assert(
    refused(JSON.stringify({ repos: [] })).includes("no repos"),
    "an empty corpus",
  );
  assert(refused("{").includes("isn't a corpus list"), "text that isn't JSON");
  const twice = JSON.stringify({
    repos: [
      { name: "hono", url: "https://x", commit: SHA, dir: "src" },
      { name: "hono", url: "https://y", commit: SHA, dir: "src" },
    ],
  });
  assert(refused(twice).includes("listed twice"), "a name given twice");
});

test("names pick repos in the order given, and an unknown name is an error", () => {
  const c = corpus();
  let all: Pin[] = [];
  let some: Pin[] = [];
  try {
    all = picked(c, []);
    some = picked(c, ["zod"]);
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  assert(all.length === 2, "no names picks every repo");
  assert(some.length === 1 && some[0]!.name === "zod", "a name picks its repo");
  let message = "";
  try {
    picked(c, ["react"]);
  } catch (e) {
    message = (e as { message: string }).message;
  }
  assert(
    message.includes("'react' isn't in the corpus") &&
      message.includes("hono, zod"),
    "an unknown name lists the corpus",
  );
});

test("a record holds the version, the pins and the ranking as fishc printed it", () => {
  let version = "";
  try {
    version = versionOf("fishc 0.1.4\n");
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  assert(version === "0.1.4", "the version fishc prints");
  let bad = "";
  try {
    versionOf("something else");
  } catch (e) {
    bad = (e as { message: string }).message;
  }
  assert(bad.includes("can't read a version"), "output that isn't a version");
  const c = corpus();
  const grades: Graded[] = [
    {
      name: "hono",
      grade: "B" as string | null,
      score: 12.5,
      files: 3,
      lines: 400,
    },
    {
      name: "zod",
      grade: null as string | null,
      score: 0.0,
      files: 1,
      lines: 10,
    },
  ];
  const text = recordText(version, c.repos, grades, '{"repos":[]}\n');
  type Record = {
    version: string;
    repos: Pin[];
    grades: Graded[];
    ranking: { repos: string[] };
  };
  let r: Record | undefined = undefined;
  try {
    r = JSON.parse<Record>(text);
  } catch (e) {
    assert(false, `the record isn't JSON: ${e.message}`);
  }
  assert(
    r!.version === "0.1.4" &&
      r!.repos.length === 2 &&
      r!.repos[1]!.name === "zod" &&
      r!.ranking.repos.length === 0,
    "every part read back",
  );
  assert(
    r!.grades.length === 2 &&
      r!.grades[0]!.grade === "B" &&
      r!.grades[1]!.grade === null &&
      r!.grades[0]!.lines === 400,
    "each repo's grade read back",
  );
});
