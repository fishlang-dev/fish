// The portability leaderboard's content in scripts/standings.fsh: reading records, ordering
// releases by version, what a release unblocked, and the page. In process, importing only the scripts.
import { readCorpus, type Corpus } from "../../scripts/pinned.fsh";
import {
  gradeChanges,
  ordered,
  page,
  readRelease,
  unblocked,
  type Release,
} from "../../scripts/standings.fsh";

const SHA = "f2d18687692ee6300620f80f392f9eaea2c1ab29";

function release(text: string): Release {
  try {
    return readRelease(text);
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  return {
    version: "",
    repos: [],
    ranking: {
      curve: { start: { files: 0, lines: 0, share: 0.0 }, steps: [] },
    },
  };
}

function recorded(
  version: string,
  share: string,
  steps: string,
  grades: string,
): Release {
  const graded = grades === "" ? "" : `"grades": [${grades}],`;
  return release(
    `{"version": "${version}", "repos": [], ${graded} "ranking": {"repos": [], "curve": {"start": {"files": 1, "lines": 10, "share": ${share}}, "steps": [${steps}], "unread": []}}}`,
  );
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
            dir: "src",
          },
        ],
      }),
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  return { repos: [] };
}

const REGEX = `{"feature": "regex", "rules": [], "plan": null, "files": 2, "lines": 300}`;
const GENERATORS = `{"feature": "generators", "rules": [], "files": 1, "lines": 100}`;

test("a record that isn't a release's ranking is refused", () => {
  let message = "";
  try {
    readRelease(
      `{"version": "latest", "repos": [], "ranking": {"curve": {"start": {"files": 0, "lines": 0, "share": 0}, "steps": []}}}`,
    );
  } catch (e) {
    message = (e as { message: string }).message;
  }
  assert(
    message.includes("isn't a release version"),
    "a version that isn't one",
  );
  message = "";
  try {
    readRelease("{");
  } catch (e) {
    message = (e as { message: string }).message;
  }
  assert(message.includes("isn't a ranking record"), "text that isn't JSON");
});

test("releases are ordered by version number, not by text", () => {
  const rs = ordered([
    recorded("0.1.10", "1", "", ""),
    recorded("0.1.4", "1", "", ""),
    recorded("0.2.0", "1", "", ""),
    recorded("0.1.5", "1", "", ""),
  ]);
  assert(
    rs.map((r) => r.version).join(" ") === "0.1.4 0.1.5 0.1.10 0.2.0",
    "numeric order",
  );
});

test("a release unblocked the features the one before waited on and it doesn't", () => {
  const then = recorded("0.1.4", "12.5", `${REGEX}, ${GENERATORS}`, "");
  const now = recorded("0.1.5", "62.5", GENERATORS, "");
  const freed = unblocked(then, now);
  assert(
    freed.length === 1 &&
      freed[0]!.feature === "regex" &&
      freed[0]!.lines === 300,
    "regex, with its lines",
  );
  assert(
    unblocked(now, now).length === 0,
    "nothing when the curve is the same",
  );
});

test("grade changes count only repos graded in both releases, a null grade included", () => {
  const then = recorded(
    "0.1.4",
    "1",
    "",
    `{"name": "hono", "grade": "D", "score": 60, "files": 1, "lines": 10}, {"name": "zod", "grade": "B", "score": 5, "files": 1, "lines": 10}`,
  );
  const now = recorded(
    "0.1.5",
    "1",
    "",
    `{"name": "hono", "grade": "C", "score": 40, "files": 1, "lines": 10}, {"name": "zod", "grade": null, "score": 0, "files": 1, "lines": 10}, {"name": "ky", "grade": "A", "score": 1, "files": 1, "lines": 10}`,
  );
  const c = gradeChanges(then, now);
  assert(c.length === 2, "hono and zod changed; ky is new");
  assert(
    c[0]!.name === "hono" && c[0]!.then === "D" && c[0]!.now === "C",
    "hono from D to C",
  );
  assert(
    c[1]!.name === "zod" && c[1]!.now === "no grade",
    "zod lost its grade",
  );
  assert(
    gradeChanges(recorded("0.1.3", "1", "", ""), now).length === 0,
    "nothing against a record without grades",
  );
});

test("the page shows the latest grades, every release's, and what each unblocked, escaped", () => {
  const then = recorded(
    "0.1.4",
    "12.5",
    `{"feature": "a <b>", "files": 2, "lines": 300}`,
    "",
  );
  const now = recorded(
    "0.1.5",
    "62.5",
    "",
    `{"name": "hono", "grade": "C", "score": 40, "files": 3, "lines": 400}`,
  );
  const html = page(corpus(), [then, now]);
  assert(html.startsWith("<!DOCTYPE html>"), "a whole page");
  assert(
    html.includes("<h2>Grades in 0.1.5</h2>"),
    "the latest release's grades",
  );
  assert(
    html.includes(
      '<a href="https://github.com/honojs/hono">hono</a></td><td>C</td>',
    ),
    "hono's grade, linked to its repo",
  );
  assert(
    html.includes('zod</a></td><td colspan="4">not graded in this release'),
    "a pinned repo the release didn't grade",
  );
  assert(
    html.includes("<code>a &lt;b&gt;</code>, used by 2 files (300 lines)"),
    "the unblocked feature, escaped",
  );
  assert(
    html.includes("62.5% of the corpus's lines portable, from 12.5% in 0.1.4"),
    "the share's change",
  );
  assert(
    page(corpus(), []).includes("No release has recorded a ranking yet"),
    "an empty leaderboard",
  );
});
