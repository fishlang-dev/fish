// The survey-fish GitHub Action, compiled with `fishc build --target js --lib` and driven by
// `survey-fish/dist/index.js`. Surveys the base commit and the head, writes the comparison as
// Markdown to the job summary, sets outputs, and keeps one comment per project path on the PR.
import { join } from "std:path";

export type ExecResult = {
  status: i64;
  stdout: string;
  stderr: string;
};

export type SurveyHost = {
  env: (name: string) => string;
  pid: () => i64;
  which: (cmd: string) => string;
  isExecutable: (path: string) => boolean;
  isDir: (path: string) => boolean;
  mkdir: (path: string) => void;
  rmrf: (path: string) => void;
  writeFile: (path: string, content: string) => void;
  appendFile: (path: string, content: string) => void;
  exec: (cmd: string, args: string[], ghToken: string) => ExecResult;
  log: (msg: string) => void;
  error: (msg: string) => void;
};

type GhComment = {
  id: i64;
  body?: string | null;
};

const WORSE_PREFIX = "fishc survey: worse than the baseline: ";

function fail(host: Ref<SurveyHost>, message: string): i64 {
  host.error(`::error::survey-fish: ${message}`);
  return 1;
}

export function parseWorseReasons(stderr: string): string[] {
  let out: string[] = [];
  for (const raw of stderr.split("\n")) {
    const line = raw.endsWith("\r") ? raw.slice(0, -1) : raw;
    if (line.startsWith(WORSE_PREFIX)) {
      out.push(`- ${line.slice(WORSE_PREFIX.length as i64)}`);
    }
  }
  return out;
}

function matchInPage(page: Ref<GhComment[]>, marker: string): string {
  for (const item of page) {
    const body = item.body ?? "";
    if (body.startsWith(marker)) return item.id.toString();
  }
  return "";
}

export function findCommentId(commentsJson: string, marker: string): string {
  const trimmed = commentsJson.trim();
  if (trimmed === "") return "";
  try {
    const pages = JSON.parse<GhComment[][]>(trimmed);
    for (const page of pages) {
      const hit = matchInPage(page, marker);
      if (hit !== "") return hit;
    }
    return "";
  } catch {
    // Fall through to flat array format.
  }
  try {
    const page = JSON.parse<GhComment[]>(trimmed);
    return matchInPage(page, marker);
  } catch {
    return "";
  }
}

function hasFishc(host: Ref<SurveyHost>, fishc: string): boolean {
  if (fishc.includes("/")) return host.isExecutable(fishc);
  return host.which(fishc) !== "";
}

function isValidBase(base: string): boolean {
  if (base === "" || base.startsWith("-")) return false;
  for (let i: usize = 0; i < base.length; i++) {
    const c = base.charCodeAt(i);
    if (c <= 32 || c >= 127) return false;
  }
  return true;
}

export function runSurvey(host: SurveyHost): i64 {
  const fishcEnv = host.env("FISHC").trim();
  const fishc = fishcEnv === "" ? "fishc" : fishcEnv;
  const pathEnv = host.env("INPUT_PATH").trim();
  const path = pathEnv === "" ? "." : pathEnv;
  const base = host.env("INPUT_BASE").trim();

  if (!hasFishc(host, fishc)) {
    return fail(
      host,
      "fishc isn't on PATH; run fishlang-dev/fish/setup-fish first",
    );
  }
  if (base === "") {
    return fail(
      host,
      "no base commit to compare with; run on pull_request events or give the base input",
    );
  }
  if (!isValidBase(base)) {
    return fail(host, `invalid base commit '${base}'`);
  }

  const runnerTemp = host.env("RUNNER_TEMP").trim();
  const tmpDir = host.env("TMPDIR").trim();
  const tmpBase =
    runnerTemp !== "" ? runnerTemp : tmpDir !== "" ? tmpDir : "/tmp";
  const work = join(tmpBase, `survey-fish-${host.pid()}`);
  host.rmrf(work);
  host.mkdir(work);
  const report = join(work, "report.md");
  const baseDir = join(work, "base");
  const baseJson = join(work, "base.json");
  const marker = `<!-- fishc-survey ${path} -->`;

  // A shallow checkout lacks the base commit; it is fetched alone.
  const hasBase = host.exec("git", ["cat-file", "-e", `${base}^{commit}`], "");
  if (hasBase.status !== 0) {
    const fetched = host.exec(
      "git",
      ["fetch", "-q", "--no-tags", "--depth=1", "origin", base],
      "",
    );
    if (fetched.status !== 0) {
      if (fetched.stderr !== "") host.error(fetched.stderr.trim());
      return fail(host, `couldn't fetch base commit ${base}`);
    }
  }

  const added = host.exec(
    "git",
    ["worktree", "add", "-q", "--detach", baseDir, base],
    "",
  );
  if (added.status !== 0) {
    if (added.stderr !== "") host.error(added.stderr.trim());
    return fail(host, `couldn't check out base commit ${base}`);
  }

  let reportText = `${marker}\n`;
  let worse = false;
  try {
    const baseProject = join(baseDir, path);
    let compared = false;
    if (host.isDir(baseProject)) {
      const baseSurvey = host.exec(
        fishc,
        ["survey", baseProject, "--json"],
        "",
      );
      if (baseSurvey.status === 0) {
        compared = true;
        host.writeFile(baseJson, baseSurvey.stdout);
        const cmp = host.exec(
          fishc,
          [
            "survey",
            path,
            "--compare",
            baseJson,
            "--format",
            "md",
            "--fail-on-worse",
          ],
          "",
        );
        if (cmp.status === 0) {
          reportText += cmp.stdout;
        } else if (cmp.status === 1) {
          worse = true;
          reportText += cmp.stdout;
          reportText += "\n**Worse than the base branch:**\n\n";
          const reasons = parseWorseReasons(cmp.stderr);
          for (const line of reasons) {
            reportText += `${line}\n`;
          }
        } else {
          if (cmp.stderr !== "") host.error(cmp.stderr.trim());
          return fail(
            host,
            `fishc survey couldn't compare ${path} with the base`,
          );
        }
      }
    }

    if (!compared) {
      const fresh = host.exec(fishc, ["survey", path, "--format", "md"], "");
      if (fresh.status !== 0) {
        if (fresh.stderr !== "") host.error(fresh.stderr.trim());
        return fail(host, `fishc survey couldn't survey ${path}`);
      }
      reportText += fresh.stdout;
      reportText += `\nThe base commit has no project at \`${path}\` to survey, so nothing is compared.\n`;
    }
  } finally {
    host.exec("git", ["worktree", "remove", "--force", baseDir], "");
  }

  host.writeFile(report, reportText);

  const stepSummary = host.env("GITHUB_STEP_SUMMARY");
  if (stepSummary !== "") {
    host.appendFile(stepSummary, reportText);
  }
  const githubOutput = host.env("GITHUB_OUTPUT");
  if (githubOutput !== "") {
    const flag = worse ? "true" : "false";
    host.appendFile(githubOutput, `worse=${flag}\nreport=${report}\n`);
  }

  const commentEnv = host.env("INPUT_COMMENT").trim();
  const shouldComment = commentEnv === "" ? true : commentEnv === "true";
  const pr = host.env("INPUT_PR").trim();
  if (shouldComment && pr !== "") {
    const inputToken = host.env("INPUT_TOKEN").trim();
    const ghToken =
      inputToken !== "" ? inputToken : host.env("GH_TOKEN").trim();
    const repo = `repos/${host.env("GITHUB_REPOSITORY").trim()}/issues`;
    const list = host.exec(
      "gh",
      ["api", "--paginate", "--slurp", `${repo}/${pr}/comments`],
      ghToken,
    );
    const id = list.status === 0 ? findCommentId(list.stdout, marker) : "";
    if (id !== "") {
      const edit = host.exec(
        "gh",
        [
          "api",
          "-X",
          "PATCH",
          `${repo}/comments/${id}`,
          "-F",
          `body=@${report}`,
        ],
        ghToken,
      );
      if (edit.status !== 0) {
        const msg = (edit.stderr !== "" ? edit.stderr : edit.stdout).trim();
        host.log(`::warning::survey-fish: couldn't edit the comment: ${msg}`);
      }
    } else {
      const post = host.exec(
        "gh",
        ["api", `${repo}/${pr}/comments`, "-F", `body=@${report}`],
        ghToken,
      );
      if (post.status !== 0) {
        const msg = (post.stderr !== "" ? post.stderr : post.stdout).trim();
        host.log(
          `::warning::survey-fish: couldn't comment (a fork's token can't): ${msg}`,
        );
      }
    }
  }

  const failHyph = host.env("INPUT_FAIL-ON-WORSE").trim();
  const failUnder = host.env("INPUT_FAIL_ON_WORSE").trim();
  const failOnWorse = failHyph !== "" ? failHyph : failUnder;
  if (worse && failOnWorse === "true") {
    return fail(host, "the survey is worse than the base branch");
  }
  return 0;
}
