import { spawnSync } from "std:child_process";

// Thin, typed wrapper over the local `git` CLI using NUL-delimited machine formats.
// Always disables interactive credential prompts and guards refs and paths against option injection.

export class GitError extends Error {
  readonly exitCode: i64;
  readonly command: string;
  readonly stderr: string;

  constructor(message: string, exitCode: i64, command: string, stderr: string) {
    super(message);
    this.name = "GitError";
    this.exitCode = exitCode;
    this.command = command;
    this.stderr = stderr;
  }
}

export type GitStatusEntry = {
  path: string;
  oldPath?: string;
  index: string;
  worktree: string;
  untracked: boolean;
  unmerged: boolean;
};

export type GitStatus = {
  branch: string;
  oid: string;
  upstream?: string;
  ahead: i64;
  behind: i64;
  entries: GitStatusEntry[];
  staged: string[];
  unstaged: string[];
  untracked: string[];
};

export type GitLogOptions = {
  limit?: i64;
  ref?: string;
  path?: string;
};

export type GitCommit = {
  hash: string;
  shortHash: string;
  authorName: string;
  authorEmail: string;
  authorDate: string;
  subject: string;
  body: string;
  parents: string[];
};

export type GitBranch = {
  name: string;
  oid: string;
  current: boolean;
  upstream?: string;
  remote: boolean;
};

export type GitChangedFile = {
  status: string;
  path: string;
  oldPath?: string;
};

export type GitWorktree = {
  path: string;
  head: string;
  branch?: string;
  bare: boolean;
  detached: boolean;
  locked: boolean;
  prunable: boolean;
};

export type GitAddWorktreeOptions = {
  branch?: string;
  newBranch?: string;
  startPoint?: string;
  detach?: boolean;
};

export type GitRemoveWorktreeOptions = {
  force?: boolean;
};

export type GitCommitOptions = {
  author?: string;
  allowEmpty?: boolean;
};

function assertNoNul(
  value: string,
  label: string,
  command: string,
): void throws GitError {
  if (value.includes("\0")) {
    throw new GitError(
      `git ${label} must not contain NUL bytes`,
      -1,
      command,
      "",
    );
  }
}

function assertValidRef(
  ref: string,
  label: string,
  command: string,
): void throws GitError {
  if (ref === "") {
    throw new GitError(`git ${label} must not be empty`, -1, command, "");
  }
  assertNoNul(ref, label, command);
  if (ref.startsWith("-")) {
    throw new GitError(
      `git ${label} must not start with '-': ${ref}`,
      -1,
      command,
      "",
    );
  }
}

function assertNonEmptyPath(
  path: string,
  label: string,
  command: string,
): void throws GitError {
  if (path === "") {
    throw new GitError(`git ${label} must not be empty`, -1, command, "");
  }
  assertNoNul(path, label, command);
}

function gitEnv(): { [name: string]: string } {
  return {
    ...process.env,
    GIT_TERMINAL_PROMPT: "0",
    GIT_ASKPASS: "",
    GCM_INTERACTIVE: "never",
  };
}

function runGit(cwd: string, args: string[]): string throws GitError {
  const command = ["git", ...args].join(" ");
  const res = spawnSync("git", args, { cwd, env: gitEnv() });
  const decoder = new TextDecoder();
  const stderr = decoder.decode(res.stderr);
  const failed = res.error;
  if (failed !== null) {
    const detail = failed.message;
    const msg = stderr.trim() !== "" ? stderr.trim() : detail;
    throw new GitError(msg, -1, command, msg);
  }
  const code = res.status ?? -1;
  if (code !== 0) {
    const trimmed = stderr.trim();
    const msg =
      trimmed !== ""
        ? trimmed
        : `git exited with status ${String(code)}: ${command}`;
    throw new GitError(msg, code, command, stderr);
  }
  return decoder.decode(res.stdout);
}

function hasHead(cwd: string): boolean {
  const res = spawnSync("git", ["rev-parse", "--verify", "HEAD"], {
    cwd,
    env: gitEnv(),
  });
  return res.error === null && res.status === 0;
}

// Splits `record` on the first `spaces` ASCII space characters so the final element preserves
// any spaces, quotes, or newlines inside a file path.
function splitLeadingFields(record: string, spaces: usize): string[] {
  let out: string[] = [];
  let start: i64 = 0;
  for (let i: usize = 0; i < spaces; i++) {
    const next = record.indexOf(" ", start);
    if (next < 0) break;
    out.push(record.slice(start, next));
    start = next + 1;
  }
  out.push(record.slice(start));
  return out;
}

function parseIntField(raw: string): i64 {
  const n = parseInt(raw, 10);
  return n ?? 0;
}

function parseStatus(raw: string): GitStatus {
  let branch = "";
  let oid = "";
  let upstream: string | undefined = undefined;
  let ahead: i64 = 0;
  let behind: i64 = 0;
  let entries: GitStatusEntry[] = [];
  let staged: string[] = [];
  let unstaged: string[] = [];
  let untracked: string[] = [];

  if (raw === "") {
    return {
      branch,
      oid,
      ahead,
      behind,
      entries,
      staged,
      unstaged,
      untracked,
    };
  }

  const parts = raw.split("\0");
  let i: usize = 0;
  while (i < parts.length) {
    const rec = parts[i]!;
    i++;
    if (rec === "") continue;

    if (rec.startsWith("# branch.oid ")) {
      const val = rec.slice("# branch.oid ".length as i64);
      oid = val === "(initial)" ? "" : val;
    } else if (rec.startsWith("# branch.head ")) {
      const val = rec.slice("# branch.head ".length as i64);
      branch = val === "(detached)" ? "" : val;
    } else if (rec.startsWith("# branch.upstream ")) {
      upstream = rec.slice("# branch.upstream ".length as i64);
    } else if (rec.startsWith("# branch.ab ")) {
      const ab = rec.slice("# branch.ab ".length as i64).split(" ");
      if (ab.length >= 2) {
        const a = ab[0]!;
        const b = ab[1]!;
        ahead = parseIntField(a.startsWith("+") ? a.slice(1) : a);
        behind = parseIntField(b.startsWith("-") ? b.slice(1) : b);
      }
    } else if (rec.startsWith("1 ")) {
      const fields = splitLeadingFields(rec, 8);
      if (fields.length >= 9) {
        const xy = fields[1]!;
        const path = fields[8]!;
        const idx = xy.length >= 1 ? xy.slice(0, 1) : ".";
        const wt = xy.length >= 2 ? xy.slice(1, 2) : ".";
        entries.push({
          path: path.clone(),
          index: idx.clone(),
          worktree: wt.clone(),
          untracked: false,
          unmerged: false,
        });
        if (idx !== ".") staged.push(path.clone());
        if (wt !== ".") unstaged.push(path);
      }
    } else if (rec.startsWith("2 ")) {
      const fields = splitLeadingFields(rec, 9);
      const oldPath = i < parts.length ? parts[i]! : "";
      i++;
      if (fields.length >= 10) {
        const xy = fields[1]!;
        const path = fields[9]!;
        const idx = xy.length >= 1 ? xy.slice(0, 1) : ".";
        const wt = xy.length >= 2 ? xy.slice(1, 2) : ".";
        entries.push({
          path: path.clone(),
          oldPath,
          index: idx.clone(),
          worktree: wt.clone(),
          untracked: false,
          unmerged: false,
        });
        if (idx !== ".") staged.push(path.clone());
        if (wt !== ".") unstaged.push(path);
      }
    } else if (rec.startsWith("u ")) {
      const fields = splitLeadingFields(rec, 10);
      if (fields.length >= 11) {
        const xy = fields[1]!;
        const path = fields[10]!;
        const idx = xy.length >= 1 ? xy.slice(0, 1) : ".";
        const wt = xy.length >= 2 ? xy.slice(1, 2) : ".";
        entries.push({
          path: path.clone(),
          index: idx.clone(),
          worktree: wt.clone(),
          untracked: false,
          unmerged: true,
        });
        if (idx !== ".") staged.push(path.clone());
        if (wt !== ".") unstaged.push(path);
      }
    } else if (rec.startsWith("? ")) {
      const path = rec.slice(2);
      entries.push({
        path: path.clone(),
        index: "?",
        worktree: "?",
        untracked: true,
        unmerged: false,
      });
      untracked.push(path);
    }
  }

  let status: GitStatus = {
    branch,
    oid,
    ahead,
    behind,
    entries,
    staged,
    unstaged,
    untracked,
  };
  if (upstream !== undefined) status.upstream = upstream;
  return status;
}

function parseLog(raw: string): GitCommit[] {
  let out: GitCommit[] = [];
  if (raw === "") return out;
  for (const rec of raw.split("\0")) {
    if (rec === "") continue;
    const fields = rec.split("\x1f");
    if (fields.length < 8) continue;
    const rawParents = fields[7]!.trim();
    let parents: string[] = [];
    if (rawParents !== "") {
      for (const p of rawParents.split(" ")) {
        if (p !== "") parents.push(p);
      }
    }
    const rawBody = fields[6]!;
    const body = rawBody.endsWith("\n")
      ? rawBody.slice(0, (rawBody.length as i64) - 1)
      : rawBody;
    out.push({
      hash: fields[0]!,
      shortHash: fields[1]!,
      authorName: fields[2]!,
      authorEmail: fields[3]!,
      authorDate: fields[4]!,
      subject: fields[5]!,
      body,
      parents,
    });
  }
  return out;
}

function parseBranches(raw: string): GitBranch[] {
  let out: GitBranch[] = [];
  if (raw === "") return out;
  for (const line of raw.split("\n")) {
    if (line === "") continue;
    const fields = line.split("\x1f");
    if (fields.length < 6) continue;
    const symref = fields[5]!;
    if (symref !== "") continue;
    const name = fields[0]!;
    const oid = fields[1]!;
    const current = fields[2]! === "*";
    const upstream = fields[3]!;
    const fullRef = fields[4]!;
    const remote = fullRef.startsWith("refs/remotes/");
    let item: GitBranch = { name, oid, current, remote };
    if (upstream !== "") item.upstream = upstream;
    out.push(item);
  }
  return out;
}

function parseChangedFiles(raw: string): GitChangedFile[] {
  let out: GitChangedFile[] = [];
  if (raw === "") return out;
  const parts = raw.split("\0");
  let i: usize = 0;
  while (i < parts.length) {
    const rawStatus = parts[i]!;
    i++;
    if (rawStatus === "") continue;
    const status = rawStatus.slice(0, 1);
    if (status === "R" || status === "C") {
      const oldPath = i < parts.length ? parts[i]! : "";
      i++;
      const path = i < parts.length ? parts[i]! : "";
      i++;
      out.push({ status, path, oldPath });
    } else {
      const path = i < parts.length ? parts[i]! : "";
      i++;
      out.push({ status, path });
    }
  }
  return out;
}

function parseWorktrees(raw: string): GitWorktree[] {
  let out: GitWorktree[] = [];
  if (raw === "") return out;
  let path = "";
  let head = "";
  let branch: string | undefined = undefined;
  let bare = false;
  let detached = false;
  let locked = false;
  let prunable = false;

  for (const token of raw.split("\0")) {
    if (token === "") {
      if (path !== "") {
        let item: GitWorktree = {
          path: path.clone(),
          head: head.clone(),
          bare,
          detached,
          locked,
          prunable,
        };
        if (branch !== undefined) item.branch = branch.clone();
        out.push(item);
        path = "";
        head = "";
        branch = undefined;
        bare = false;
        detached = false;
        locked = false;
        prunable = false;
      }
      continue;
    }
    if (token.startsWith("worktree ")) {
      path = token.slice("worktree ".length as i64);
    } else if (token.startsWith("HEAD ")) {
      head = token.slice("HEAD ".length as i64);
    } else if (token.startsWith("branch ")) {
      const full = token.slice("branch ".length as i64);
      branch = full.startsWith("refs/heads/")
        ? full.slice("refs/heads/".length as i64)
        : full;
    } else if (token === "bare") {
      bare = true;
    } else if (token === "detached") {
      detached = true;
    } else if (token === "locked" || token.startsWith("locked ")) {
      locked = true;
    } else if (token === "prunable" || token.startsWith("prunable ")) {
      prunable = true;
    }
  }
  if (path !== "") {
    let item: GitWorktree = {
      path,
      head,
      bare,
      detached,
      locked,
      prunable,
    };
    if (branch !== undefined) item.branch = branch;
    out.push(item);
  }
  return out;
}

// A handle to a local git repository rooted at `root()`.
export class GitRepo {
  private readonly dir: string;

  constructor(dir: string) {
    this.dir = dir;
  }

  root(): string {
    return this.dir.clone();
  }

  status(): GitStatus throws GitError {
    const out = runGit(this.dir, [
      "status",
      "--porcelain=v2",
      "-z",
      "--branch",
    ]);
    return parseStatus(out);
  }

  log(options: GitLogOptions = {}): GitCommit[] throws GitError {
    const ref = options.ref;
    const path = options.path;
    const limit = options.limit;
    if (ref !== undefined) assertValidRef(ref, "ref", "git log");
    if (path !== undefined) assertNonEmptyPath(path, "path", "git log");
    if (limit !== undefined && limit < 0) {
      throw new GitError(
        "git log limit must not be negative",
        -1,
        "git log",
        "",
      );
    }
    if (limit === 0) return [];
    let args: string[] = [
      "log",
      "-z",
      "--format=%H%x1f%h%x1f%an%x1f%ae%x1f%aI%x1f%s%x1f%b%x1f%P",
    ];
    if (limit !== undefined) {
      args.push("-n");
      args.push(String(limit));
    }
    if (ref !== undefined) args.push(ref);
    args.push("--");
    if (path !== undefined) args.push(path);
    return parseLog(runGit(this.dir, args));
  }

  branches(): GitBranch[] throws GitError {
    const out = runGit(this.dir, [
      "for-each-ref",
      "--format=%(refname:short)%1f%(objectname)%1f%(HEAD)%1f%(upstream:short)%1f%(refname)%1f%(symref)",
      "refs/heads",
      "refs/remotes",
    ]);
    return parseBranches(out);
  }

  changedFiles(
    fromRef: string,
    toRef?: string,
  ): GitChangedFile[] throws GitError {
    assertValidRef(fromRef, "fromRef", "git diff");
    if (toRef !== undefined) assertValidRef(toRef, "toRef", "git diff");
    let args: string[] = ["diff", "--name-status", "-z", fromRef];
    if (toRef !== undefined) args.push(toRef);
    args.push("--");
    return parseChangedFiles(runGit(this.dir, args));
  }

  revParse(ref: string): string throws GitError {
    assertValidRef(ref, "ref", "git rev-parse");
    return runGit(this.dir, ["rev-parse", "--verify", ref]).trim();
  }

  worktrees(): GitWorktree[] throws GitError {
    const out = runGit(this.dir, ["worktree", "list", "--porcelain", "-z"]);
    return parseWorktrees(out);
  }

  addWorktree(
    path: string,
    options: GitAddWorktreeOptions = {},
  ): void throws GitError {
    assertNonEmptyPath(path, "path", "git worktree add");
    const branch = options.branch;
    const newBranch = options.newBranch;
    const startPoint = options.startPoint;
    if (branch !== undefined)
      assertValidRef(branch, "branch", "git worktree add");
    if (newBranch !== undefined)
      assertValidRef(newBranch, "newBranch", "git worktree add");
    if (startPoint !== undefined)
      assertValidRef(startPoint, "startPoint", "git worktree add");
    let args: string[] = ["worktree", "add"];
    if (options.detach === true) args.push("--detach");
    if (newBranch !== undefined) {
      args.push("-b");
      args.push(newBranch);
    }
    args.push("--");
    args.push(path);
    if (newBranch !== undefined && startPoint !== undefined) {
      args.push(startPoint);
    } else if (branch !== undefined) {
      args.push(branch);
    } else if (startPoint !== undefined) {
      args.push(startPoint);
    }
    runGit(this.dir, args);
  }

  removeWorktree(
    path: string,
    options: GitRemoveWorktreeOptions = {},
  ): void throws GitError {
    assertNonEmptyPath(path, "path", "git worktree remove");
    let args: string[] = ["worktree", "remove"];
    if (options.force === true) args.push("--force");
    args.push("--");
    args.push(path);
    runGit(this.dir, args);
  }

  add(paths: string[]): void throws GitError {
    if (paths.length === 0) return;
    let args: string[] = ["add", "--"];
    for (const p of paths) {
      assertNonEmptyPath(p, "path", "git add");
      args.push(p);
    }
    runGit(this.dir, args);
  }

  unstage(paths: string[]): void throws GitError {
    if (paths.length === 0) return;
    for (const p of paths) {
      assertNonEmptyPath(p, "path", "git unstage");
    }
    if (hasHead(this.dir)) {
      runGit(this.dir, ["reset", "-q", "HEAD", "--", ...paths]);
    } else {
      runGit(this.dir, ["rm", "--cached", "-q", "--", ...paths]);
    }
  }

  commit(
    message: string,
    options: GitCommitOptions = {},
  ): string throws GitError {
    assertNoNul(message, "message", "git commit");
    const author = options.author;
    if (author !== undefined) assertNoNul(author, "author", "git commit");
    let args: string[] = ["commit", "-m", message];
    if (options.allowEmpty === true) args.push("--allow-empty");
    if (author !== undefined) args.push(`--author=${author}`);
    runGit(this.dir, args);
    return this.revParse("HEAD");
  }
}

export function openRepo(dir: string): GitRepo throws GitError {
  assertNonEmptyPath(dir, "dir", "git rev-parse");
  const top = runGit(dir, ["rev-parse", "--show-toplevel"]).trim();
  return new GitRepo(top);
}

export function root(dir: string): string throws GitError {
  return openRepo(dir).root();
}

export function status(dir: string): GitStatus throws GitError {
  return openRepo(dir).status();
}

export function log(
  dir: string,
  options: GitLogOptions = {},
): GitCommit[] throws GitError {
  return openRepo(dir).log(options);
}

export function branches(dir: string): GitBranch[] throws GitError {
  return openRepo(dir).branches();
}

export function changedFiles(
  dir: string,
  fromRef: string,
  toRef?: string,
): GitChangedFile[] throws GitError {
  return openRepo(dir).changedFiles(fromRef, toRef);
}

export function revParse(dir: string, ref: string): string throws GitError {
  return openRepo(dir).revParse(ref);
}

export function worktrees(dir: string): GitWorktree[] throws GitError {
  return openRepo(dir).worktrees();
}

export function addWorktree(
  dir: string,
  path: string,
  options: GitAddWorktreeOptions = {},
): void throws GitError {
  openRepo(dir).addWorktree(path, options);
}

export function removeWorktree(
  dir: string,
  path: string,
  options: GitRemoveWorktreeOptions = {},
): void throws GitError {
  openRepo(dir).removeWorktree(path, options);
}

export function add(dir: string, paths: string[]): void throws GitError {
  openRepo(dir).add(paths);
}

export function unstage(dir: string, paths: string[]): void throws GitError {
  openRepo(dir).unstage(paths);
}

export function commit(
  dir: string,
  message: string,
  options: GitCommitOptions = {},
): string throws GitError {
  return openRepo(dir).commit(message, options);
}
