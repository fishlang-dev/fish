// case: std_git
// Exercises std:git read operations, staging/unstaging/committing with spaces and leading-dash
// filenames, worktree add/list/remove, option-injection refusal, and GitError diagnostics.
// expect: init:ok
// expect: stage:ok
// expect: commit:ok
// expect: log:ok
// expect: diff:ok
// expect: worktree:ok
// expect: helpers:ok
// expect: security:ok
// expect: error:ok
import { spawnSync } from "std:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import {
  GitError,
  log as gitLog,
  openRepo,
  revParse as gitRevParse,
  status as gitStatus,
} from "std:git";
import { tmpdir } from "std:os";
import { join } from "std:path";

function runSetup(cwd: string, args: string[]): void {
  const res = spawnSync("git", args.clone(), { cwd });
  assert(
    res.error === null && res.status === 0,
    `setup git ${args.join(" ")} failed: ${new TextDecoder().decode(res.stderr)}`,
  );
}

function main(): void throws IoError | GitError {
  const base = mkdtempSync(join(tmpdir(), "fish-std-git-"));
  const repoDir = join(base, "repo");
  const subDir = join(repoDir, "nested");
  const wtDir = join(base, "wt-feature");
  mkdirSync(subDir, { recursive: true });

  try {
    runSetup(repoDir, ["init", "-b", "main"]);
    runSetup(repoDir, ["config", "user.name", "Test User"]);
    runSetup(repoDir, ["config", "user.email", "test@example.com"]);

    const repo = openRepo(subDir);
    assert(repo.root().endsWith("/repo"), `unexpected root: ${repo.root()}`);

    const unborn = repo.status();
    assert(unborn.branch === "main", `expected main, got ${unborn.branch}`);
    assert(
      unborn.oid === "",
      `expected empty oid on unborn repo, got ${unborn.oid}`,
    );
    assert(unborn.entries.length === 0, "expected clean unborn repo");
    console.log("init:ok");

    // Stage and unstage files with spaces and leading dashes on an unborn branch.
    writeFileSync(join(repoDir, "hello world.txt"), "hello\n");
    writeFileSync(join(repoDir, "-leading-dash.txt"), "dash\n");
    writeFileSync(join(subDir, "note.txt"), "nested\n");

    repo.add(["hello world.txt", "-leading-dash.txt", "nested/note.txt"]);
    const stagedAll = repo.status();
    assert(
      stagedAll.staged.includes("hello world.txt"),
      "hello world.txt should be staged",
    );
    assert(
      stagedAll.staged.includes("-leading-dash.txt"),
      "-leading-dash.txt should be staged",
    );
    assert(
      stagedAll.staged.includes("nested/note.txt"),
      "nested/note.txt should be staged",
    );

    repo.unstage(["-leading-dash.txt"]);
    const afterUnstage = repo.status();
    assert(
      !afterUnstage.staged.includes("-leading-dash.txt"),
      "-leading-dash.txt should no longer be staged",
    );
    assert(
      afterUnstage.untracked.includes("-leading-dash.txt"),
      "-leading-dash.txt should be untracked",
    );
    console.log("stage:ok");

    // Re-stage and create the initial commit with an explicit author and body.
    repo.add(["-leading-dash.txt"]);
    const sha1 = repo.commit("Initial commit\n\nFirst body line", {
      author: "Alice <alice@example.com>",
    });
    assert(sha1.length === 40, `expected 40-char sha, got ${sha1}`);
    assert(repo.revParse("HEAD") === sha1, "HEAD should match sha1");

    const clean1 = repo.status();
    assert(clean1.oid === sha1, "status oid should match sha1");
    assert(clean1.entries.length === 0, "repo should be clean after commit");

    // Modify one file, add another, test unstage after HEAD exists, then commit both.
    writeFileSync(join(repoDir, "hello world.txt"), "hello updated\n");
    writeFileSync(join(repoDir, "second.txt"), "two\n");
    repo.add(["second.txt"]);
    const mid = repo.status();
    assert(mid.staged.includes("second.txt"), "second.txt should be staged");
    assert(
      mid.unstaged.includes("hello world.txt"),
      "hello world.txt should be unstaged",
    );
    repo.unstage(["second.txt"]);
    const afterUnstage2 = repo.status();
    assert(afterUnstage2.staged.length === 0, "staged should be empty");
    assert(
      afterUnstage2.untracked.includes("second.txt"),
      "second.txt should be untracked again",
    );

    repo.add(["hello world.txt", "second.txt"]);
    const sha2 = repo.commit("Second commit");
    assert(sha2.length === 40 && sha2 !== sha1, "sha2 should differ from sha1");

    const sha3 = repo.commit("Empty release marker", { allowEmpty: true });
    assert(sha3.length === 40 && sha3 !== sha2, "sha3 should differ from sha2");
    console.log("commit:ok");

    // Log queries: full, limited, and path-filtered with a leading-dash path.
    const allCommits = repo.log();
    assert(
      allCommits.length === 3,
      `expected 3 commits, got ${allCommits.length}`,
    );
    assert(allCommits[0]!.hash === sha3, "latest commit should be sha3");
    assert(
      allCommits[0]!.parents.length === 1 &&
        allCommits[0]!.parents[0]! === sha2,
      "sha3 parent should be sha2",
    );
    assert(allCommits[2]!.hash === sha1, "oldest commit should be sha1");
    assert(
      allCommits[2]!.authorName === "Alice",
      `unexpected authorName: ${allCommits[2]!.authorName}`,
    );
    assert(
      allCommits[2]!.authorEmail === "alice@example.com",
      `unexpected authorEmail: ${allCommits[2]!.authorEmail}`,
    );
    assert(
      allCommits[2]!.subject === "Initial commit",
      `unexpected subject: ${allCommits[2]!.subject}`,
    );
    assert(
      allCommits[2]!.body === "First body line",
      `unexpected body: ${allCommits[2]!.body}`,
    );
    assert(
      allCommits[2]!.parents.length === 0,
      "initial commit should have no parents",
    );

    const limited = repo.log({ limit: 1 });
    assert(
      limited.length === 1 && limited[0]!.hash === sha3,
      "limit: 1 failed",
    );

    const dashLog = repo.log({ path: "-leading-dash.txt" });
    assert(
      dashLog.length === 1 && dashLog[0]!.hash === sha1,
      "path log for -leading-dash.txt failed",
    );
    console.log("log:ok");

    // Diff between sha1 and sha2.
    const changes = repo.changedFiles(sha1, sha2);
    assert(
      changes.length === 2,
      `expected 2 changed files, got ${changes.length}`,
    );
    const sawMod = changes.some(
      (c) => c.path === "hello world.txt" && c.status === "M",
    );
    const sawAdd = changes.some(
      (c) => c.path === "second.txt" && c.status === "A",
    );
    assert(sawMod && sawAdd, "changedFiles missing expected entries");
    console.log("diff:ok");

    // Worktrees and branches.
    repo.addWorktree(wtDir, { newBranch: "feature-wt", startPoint: sha2 });
    const wts = repo.worktrees();
    assert(wts.length === 2, `expected 2 worktrees, got ${wts.length}`);
    const linked = wts.find((w) => w.branch === "feature-wt");
    assert(linked !== undefined, "feature-wt worktree not found");
    assert(linked!.head === sha2, "feature-wt head should match sha2");
    assert(
      !linked!.bare && !linked!.detached && !linked!.locked,
      "unexpected worktree flags",
    );

    const brs = repo.branches();
    assert(brs.length === 2, `expected 2 branches, got ${brs.length}`);
    const mainBr = brs.find((b) => b.name === "main");
    const featBr = brs.find((b) => b.name === "feature-wt");
    assert(
      mainBr !== undefined &&
        mainBr!.current &&
        !mainBr!.remote &&
        mainBr!.oid === sha3,
      "main branch mismatch",
    );
    assert(
      featBr !== undefined &&
        !featBr!.current &&
        !featBr!.remote &&
        featBr!.oid === sha2,
      "feature-wt branch mismatch",
    );

    repo.removeWorktree(wtDir);
    const wtsAfter = repo.worktrees();
    assert(
      wtsAfter.length === 1,
      `expected 1 worktree after remove, got ${wtsAfter.length}`,
    );
    console.log("worktree:ok");

    // Top-level helpers.
    assert(
      gitRevParse(repoDir, "HEAD") === sha3,
      "top-level revParse mismatch",
    );
    assert(gitStatus(repoDir).branch === "main", "top-level status mismatch");
    assert(
      gitLog(repoDir, { limit: 1 }).length === 1,
      "top-level log mismatch",
    );
    console.log("helpers:ok");

    // Security: option injection and NUL byte refusal.
    let refused = 0;
    try {
      repo.revParse("-evil");
    } catch (e) {
      if (e instanceof GitError && e.exitCode === -1) refused++;
    }
    try {
      repo.changedFiles("--option");
    } catch (e) {
      if (e instanceof GitError && e.exitCode === -1) refused++;
    }
    try {
      repo.log({ ref: "--all" });
    } catch (e) {
      if (e instanceof GitError && e.exitCode === -1) refused++;
    }
    try {
      repo.addWorktree(wtDir, { newBranch: "-bad-branch" });
    } catch (e) {
      if (e instanceof GitError && e.exitCode === -1) refused++;
    }
    try {
      repo.add(["bad\0path"]);
    } catch (e) {
      if (e instanceof GitError && e.exitCode === -1) refused++;
    }
    assert(refused === 5, `expected 5 security refusals, got ${refused}`);
    console.log("security:ok");

    // Non-zero exit throws GitError carrying exitCode, command, and git's stderr.
    let gotGitError = false;
    try {
      repo.revParse("refs/heads/does-not-exist");
    } catch (e) {
      if (e instanceof GitError) {
        assert(e.exitCode > 0, `expected positive exitCode, got ${e.exitCode}`);
        assert(
          e.command.includes("rev-parse"),
          `command missing rev-parse: ${e.command}`,
        );
        assert(e.stderr.trim() !== "", "expected non-empty git stderr");
        gotGitError = true;
      }
    }
    assert(gotGitError, "expected GitError on unknown ref");
    console.log("error:ok");
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
}
