// `fishc review <base>..<head>`: exported API changes, newly moving parameters, new unsafe blocks
// and C calls, capabilities gained, new hidden copies, formatters, help text, and ref validation.
import { join } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  formatReviewJson,
  formatReviewMarkdown,
  formatReviewText,
  parseReviewRange,
  reviewCommits,
  validateGitRef,
} from "../../src/review.fsh";
import { ranFor, removed, same, scratch, write } from "./support.fsh";

function committed(dir: string, file: string, src: string, message: string): void {
  write(join(dir, file), src);
  const staged = ranFor("git", ["add", file], dir);
  assert(staged.status === 0, `git add failed: ${staged.stderr}`);
  const made = ranFor(
    "git",
    [
      "-c",
      "user.name=fish",
      "-c",
      "user.email=fish@example.com",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "--quiet",
      "-m",
      message,
    ],
    dir,
  );
  assert(made.status === 0, `git commit failed: ${made.stderr}`);
}

const BASE_SRC = `export function removedFn(x: i64): i64 {
  return x + 1;
}

export function processItems(xs: Ref<i64[]>): i64 {
  return xs.length as i64;
}

function main(): void {
  const nums: i64[] = [1, 2, 3];
  console.log(processItems(nums));
  console.log(removedFn(10));
}
`;

const HEAD_SRC = `import { existsSync } from "std:fs";

declare function abs(x: i32): i32;

export function addedFn(x: i64): i64 {
  return x * 2;
}

export function processItems(xs: i64[]): i64 {
  const copy = xs.clone();
  return copy.length as i64;
}

function main(): void {
  const nums: i64[] = [1, 2, 3];
  console.log(processItems(nums));
  console.log(addedFn(10));
  if (existsSync("README.md")) {
    unsafe {
      console.log(abs(-5));
    }
  }
}
`;

test("helpOf('review') documents fishc review <base>..<head> and --markdown", () => {
  const help = helpOf("review");
  assert(help !== undefined, "expected helpOf('review') to be defined");
  assert(
    help!.includes("fishc review <base>..<head>"),
    `expected usage with <base>..<head> in:\n${help!}`,
  );
  assert(
    help!.includes("--markdown"),
    `expected --markdown in:\n${help!}`,
  );
});

test("parseReviewRange and validateGitRef handle ranges and reject flag injection", () => {
  const pair = parseReviewRange("v1.0..v2.0");
  same(pair.base, "v1.0", "base ref");
  same(pair.head, "v2.0", "head ref");

  const single = parseReviewRange("HEAD~1");
  same(single.base, "HEAD~1", "single ref base");
  same(single.head, "HEAD", "single ref defaults head to HEAD");

  const trailing = parseReviewRange("main..");
  same(trailing.base, "main", "trailing dots base");
  same(trailing.head, "HEAD", "trailing dots head");

  for (const bad of [
    "--upload-pack=evil",
    "-c",
    "HEAD --option",
    "",
    "..HEAD",
  ]) {
    let rejected = false;
    try {
      parseReviewRange(bad);
    } catch (_e) {
      rejected = true;
    }
    assert(rejected, `expected parseReviewRange(${JSON.stringify(bad)}) to reject`);
  }

  let refRejected = false;
  try {
    validateGitRef("--upload-pack=touch /tmp/pwn");
  } catch (_e) {
    refRejected = true;
  }
  assert(refRejected, "expected validateGitRef to reject leading dash");
});

test("reviewCommits rejects flag-like refs before invoking git", () => {
  const dir = scratch("fish-review-inject-");
  try {
    ranFor("git", ["init", "--quiet"], dir);
    committed(dir, "main.fsh", BASE_SRC, "base");
    let rejected = false;
    try {
      reviewCommits(dir, "--upload-pack=evil", "HEAD");
    } catch (e) {
      rejected = e.message.includes("must not start with '-'");
    }
    assert(rejected, "expected reviewCommits to reject --upload-pack=...");
  } finally {
    removed(dir);
  }
});

test("reviewCommits reports all 5 categories and formats text, Markdown, and JSON", () => {
  const dir = scratch("fish-review-");
  try {
    ranFor("git", ["init", "--quiet"], dir);
    committed(dir, "main.fsh", BASE_SRC, "base");
    committed(dir, "main.fsh", HEAD_SRC, "head");
    committed(dir, "main.fsh", `// comment only\n\n${HEAD_SRC}`, "comment");

    const report = reviewCommits(dir, "HEAD~2", "HEAD~1");

    // 1. Exported API changes
    assert(
      report.apiChanges.some(
        (c) => c.kind === "added" && c.name === "addedFn" && c.file === "main.fsh",
      ),
      `expected addedFn in apiChanges: ${formatReviewJson(report)}`,
    );
    assert(
      report.apiChanges.some(
        (c) =>
          c.kind === "removed" && c.name === "removedFn" && c.file === "main.fsh",
      ),
      `expected removedFn in apiChanges: ${formatReviewJson(report)}`,
    );
    assert(
      report.apiChanges.some(
        (c) =>
          c.kind === "changed" &&
          c.name === "processItems" &&
          c.file === "main.fsh",
      ),
      `expected processItems signature change in apiChanges: ${formatReviewJson(report)}`,
    );

    // 2. Parameters that now move instead of borrowing
    assert(
      report.movedParams.some(
        (m) =>
          m.fn === "processItems" &&
          m.param === "xs" &&
          m.was === "Ref" &&
          m.now === "owned",
      ),
      `expected processItems param xs Ref -> owned in movedParams: ${formatReviewJson(report)}`,
    );

    // 3. New unsafe blocks and C calls
    assert(
      report.newUnsafe.some(
        (u) => u.kind === "unsafe" && u.file === "main.fsh" && u.line > 0,
      ),
      `expected new unsafe block in newUnsafe: ${formatReviewJson(report)}`,
    );
    assert(
      report.newUnsafe.some(
        (u) =>
          (u.kind === "c-call" || u.kind === "extern-decl") &&
          u.detail.includes("abs") &&
          u.file === "main.fsh" &&
          u.line > 0,
      ),
      `expected new C call / declare function abs in newUnsafe: ${formatReviewJson(report)}`,
    );

    // 4. Capabilities gained
    assert(
      report.capabilitiesGained.some((cap) => cap.capability === "fs"),
      `expected fs capability gained: ${formatReviewJson(report)}`,
    );

    // 5. New hidden copies
    assert(
      report.newCopies.some(
        (cp) =>
          cp.kind === "clone" &&
          cp.file === "main.fsh" &&
          cp.detail.includes("xs.clone()"),
      ),
      `expected xs.clone() in newCopies: ${formatReviewJson(report)}`,
    );

    // Text formatter
    const text = formatReviewText(report);
    for (const needle of [
      "Review summary: HEAD~2..HEAD~1",
      "Exported API changes",
      "Parameters now moving instead of borrowing",
      "New unsafe blocks and C calls",
      "Capabilities gained",
      "New hidden copies",
      "addedFn",
      "removedFn",
      "processItems",
      "xs.clone()",
    ]) {
      assert(text.includes(needle), `expected '${needle}' in text:\n${text}`);
    }

    // Markdown formatter
    const md = formatReviewMarkdown(report);
    for (const needle of [
      "## Fish Review Summary: `HEAD~2..HEAD~1`",
      "### Exported API Changes",
      "### Parameters Now Moving Instead of Borrowing",
      "### New Unsafe Blocks and C Calls",
      "### Capabilities Gained",
      "### New Hidden Copies",
      "**Added**",
      "**Removed**",
      "**Changed**",
    ]) {
      assert(md.includes(needle), `expected '${needle}' in markdown:\n${md}`);
    }

    // JSON formatter
    const json = formatReviewJson(report);
    assert(json.includes('"version":1'), `expected version 1 in json:\n${json}`);
    assert(json.includes('"apiChanges":['), `expected apiChanges in json:\n${json}`);

    // Comment-only commit should report zero changes across all 5 categories
    const quiet = reviewCommits(dir, "HEAD~1", "HEAD");
    assert(
      quiet.apiChanges.length === 0 &&
        quiet.movedParams.length === 0 &&
        quiet.newUnsafe.length === 0 &&
        quiet.capabilitiesGained.length === 0 &&
        quiet.newCopies.length === 0,
      `expected no changes for comment-only commit, got:\n${formatReviewText(quiet)}`,
    );

    // Verify no temporary worktrees were left behind
    const listed = ranFor("git", ["worktree", "list"], dir);
    assert(
      listed.stdout.trim().split("\n").length === 1,
      `temporary worktree leaked:\n${listed.stdout}`,
    );
  } finally {
    removed(dir);
  }
});
