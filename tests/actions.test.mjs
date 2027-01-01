import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readlinkSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  mapArch,
  mapOs,
  parseClangMajor,
  runSetup,
} from "../setup-fish/dist/core.js";
import {
  findCommentId,
  parseWorseReasons,
  runSurvey,
} from "../survey-fish/dist/core.js";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");

function makeSetupHost(overrides = {}) {
  const envMap = overrides.env ?? {};
  const files = new Map(Object.entries(overrides.files ?? {}));
  const executables = new Set(overrides.executables ?? []);
  const whichMap = overrides.which ?? {};
  const symlinks = [];
  const logs = [];
  const errors = [];
  const calls = [];

  const host = {
    env: (name) => envMap[name] ?? "",
    platform: () => overrides.platform ?? "linux",
    arch: () => overrides.arch ?? "x64",
    pid: () => 4242,
    which: (cmd, _prepend) => whichMap[cmd] ?? "",
    exec: (cmd, args, pathPrepend) => {
      calls.push({ cmd, args, pathPrepend });
      if (overrides.exec) return overrides.exec(cmd, args, pathPrepend);
      return { status: 0, stdout: "", stderr: "" };
    },
    isExecutable: (p) => executables.has(p),
    mkdir: () => {},
    rmrf: (p) => {
      calls.push({ cmd: "__rmrf", args: [p], pathPrepend: "" });
    },
    symlink: (target, linkPath) => {
      symlinks.push({ target, linkPath });
    },
    readFile: (p) => files.get(p) ?? "",
    writeFile: (p, content) => {
      files.set(p, content);
    },
    appendFile: (p, content) => {
      files.set(p, (files.get(p) ?? "") + content);
    },
    sha256File: (p) =>
      overrides.sha256 ? overrides.sha256(p) : "deadbeef",
    log: (msg) => logs.push(msg),
    error: (msg) => errors.push(msg),
  };

  return { host, files, symlinks, logs, errors, calls };
}

test("setup-fish helpers: mapArch, mapOs, parseClangMajor", () => {
  assert.equal(mapArch("x64"), "x64");
  assert.equal(mapArch("x86_64"), "x64");
  assert.equal(mapArch("amd64"), "x64");
  assert.equal(mapArch("arm64"), "arm64");
  assert.equal(mapArch("aarch64"), "arm64");
  assert.equal(mapArch("riscv64"), "");

  assert.equal(mapOs("darwin"), "darwin");
  assert.equal(mapOs("Darwin"), "darwin");
  assert.equal(mapOs("linux"), "linux");
  assert.equal(mapOs("Linux"), "linux");
  assert.equal(mapOs("win32"), "");

  assert.equal(parseClangMajor("Ubuntu clang version 18.1.3 (1ubuntu1)\n"), 18);
  assert.equal(parseClangMajor("Apple clang version 16.0.0 (clang-1600)\n"), 16);
  assert.equal(parseClangMajor("clang version 14.0.6\n"), 14);
  assert.equal(parseClangMajor("not clang at all"), 0);
});

test("setup-fish restores from cache, links versioned clang, writes outputs", () => {
  const home = "/runner/.fishc";
  const cachedBin = `${home}/fishc-0.1.5-x64-linux/bin/fishc`;
  const { host, files, symlinks, logs, errors, calls } = makeSetupHost({
    env: {
      HOME: "/runner",
      INPUT_VERSION: "v0.1.5",
      INPUT_CLANG: "true",
      INPUT_CACHE: "true",
      GITHUB_OUTPUT: "/gh/output",
      GITHUB_PATH: "/gh/path",
    },
    executables: [cachedBin],
    which: {
      clang: "/usr/bin/clang",
      "clang-18": "/usr/bin/clang-18",
    },
    exec: (cmd, args) => {
      if (cmd === "/usr/bin/clang") {
        return { status: 0, stdout: "clang version 14.0.6\n", stderr: "" };
      }
      if (cmd === "/usr/bin/clang-18") {
        return { status: 0, stdout: "Ubuntu clang version 18.1.3\n", stderr: "" };
      }
      if (cmd.endsWith("/fishc") && args[0] === "--version") {
        return { status: 0, stdout: "fishc 0.1.5\n", stderr: "" };
      }
      return { status: 1, stdout: "", stderr: "unexpected" };
    },
  });

  const code = runSetup(host);
  assert.equal(code, 0);
  assert.deepEqual(errors, []);
  assert.deepEqual(symlinks, [
    { target: "/usr/bin/clang-18", linkPath: `${home}/bin/clang` },
    { target: cachedBin, linkPath: `${home}/bin/fishc` },
  ]);
  assert.equal(files.get("/gh/path"), `${home}/bin\n`);
  assert.equal(
    files.get("/gh/output"),
    `version=0.1.5\nfishc=${cachedBin}\n`,
  );
  assert.ok(logs.includes("using /usr/bin/clang-18, clang 18"));
  assert.ok(logs.includes("fishc 0.1.5 restored from the cache"));
  assert.ok(logs.includes("fishc 0.1.5"));
  assert.equal(
    calls.some((c) => c.cmd === "curl" || c.cmd === "tar"),
    false,
  );
});

test("setup-fish fails on sha256 mismatch and cleans up temp dir", () => {
  const { host, errors, calls } = makeSetupHost({
    env: {
      HOME: "/runner",
      RUNNER_TEMP: "/tmp/rt",
      INPUT_VERSION: "latest",
      INPUT_CLANG: "false",
      INPUT_CACHE: "false",
    },
    which: { curl: "/usr/bin/curl", tar: "/usr/bin/tar" },
    files: {
      "/tmp/rt/setup-fish-4242/fishc-0.1.5-x64-linux.tar.gz.sha256":
        "aaaaaaaaaaaaaaaa  fishc-0.1.5-x64-linux.tar.gz\n",
    },
    sha256: () => "bbbbbbbbbbbbbbbb",
    exec: (cmd, args) => {
      if (cmd === "curl" && args[0] === "-fsSLI") {
        return {
          status: 0,
          stdout: "https://github.com/fishlang-dev/fish/releases/tag/v0.1.5\n",
          stderr: "",
        };
      }
      if (cmd === "curl" && args[0] === "-fsSL") {
        return { status: 0, stdout: "", stderr: "" };
      }
      return { status: 0, stdout: "", stderr: "" };
    },
  });

  const code = runSetup(host);
  assert.equal(code, 1);
  assert.equal(
    errors[0],
    "::error::setup-fish: fishc-0.1.5-x64-linux.tar.gz has sha256 bbbbbbbbbbbbbbbb, and the release says aaaaaaaaaaaaaaaa",
  );
  assert.ok(
    calls.some(
      (c) => c.cmd === "__rmrf" && c.args[0] === "/tmp/rt/setup-fish-4242",
    ),
  );
});

test("setup-fish rejects invalid version and repo inputs", () => {
  for (const badVersion of ["../foo", "1.0\ninjected=1", "0.1.5/evil"]) {
    const { host, errors, calls } = makeSetupHost({
      env: {
        HOME: "/runner",
        INPUT_VERSION: badVersion,
        INPUT_CLANG: "false",
      },
    });
    assert.equal(runSetup(host), 1);
    assert.match(errors[0], /^::error::setup-fish: invalid version /);
    assert.equal(calls.length, 0);
  }

  for (const badRepo of ["--config", "file:///etc/passwd", "https://example.com/a b"]) {
    const { host, errors, calls } = makeSetupHost({
      env: {
        HOME: "/runner",
        FISHC_REPO: badRepo,
        INPUT_VERSION: "0.1.5",
        INPUT_CLANG: "false",
      },
    });
    assert.equal(runSetup(host), 1);
    assert.match(errors[0], /^::error::setup-fish: invalid FISHC_REPO /);
    assert.equal(calls.length, 0);
  }
});

test("setup-fish entrypoint runs end-to-end with cached binary", () => {
  const dir = mkdtempSync(join(tmpdir(), "setup-fish-e2e-"));
  try {
    const home = join(dir, "fishc-home");
    const arch = mapArch(process.arch);
    const os = mapOs(process.platform);
    const cachedDir = join(home, `fishc-0.1.5-${arch}-${os}`, "bin");
    mkdirSync(cachedDir, { recursive: true });
    const fakeFishc = join(cachedDir, "fishc");
    writeFileSync(fakeFishc, "#!/bin/sh\necho 'fishc 0.1.5'\n", "utf8");
    chmodSync(fakeFishc, 0o755);

    const outPath = join(dir, "github_output");
    const pathFile = join(dir, "github_path");
    const res = spawnSync(
      process.execPath,
      [join(REPO_ROOT, "setup-fish", "dist", "index.js")],
      {
        env: {
          ...process.env,
          FISHC_HOME: home,
          INPUT_VERSION: "0.1.5",
          INPUT_CLANG: "false",
          INPUT_CACHE: "true",
          GITHUB_OUTPUT: outPath,
          GITHUB_PATH: pathFile,
        },
        encoding: "utf8",
      },
    );
    assert.equal(res.status, 0, res.stderr);
    assert.match(res.stdout, /fishc 0\.1\.5 restored from the cache/);
    assert.match(res.stdout, /fishc 0\.1\.5/);
    assert.equal(
      readlinkSync(join(home, "bin", "fishc")),
      fakeFishc,
    );
    assert.equal(readFileSync(pathFile, "utf8"), `${join(home, "bin")}\n`);
    assert.equal(
      readFileSync(outPath, "utf8"),
      `version=0.1.5\nfishc=${fakeFishc}\n`,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("survey-fish helpers: parseWorseReasons and findCommentId", () => {
  assert.deepEqual(
    parseWorseReasons(
      "some noise\nfishc survey: worse than the baseline: the score rose from 0 to 10\nfishc survey: worse than the baseline: grade fell\n",
    ),
    ["- the score rose from 0 to 10", "- grade fell"],
  );

  const marker = "<!-- fishc-survey app -->";
  assert.equal(
    findCommentId(
      JSON.stringify([
        [{ id: 10, body: "unrelated" }],
        [{ id: 42, body: `${marker}\n### report` }],
      ]),
      marker,
    ),
    "42",
  );
  assert.equal(
    findCommentId(
      JSON.stringify([{ id: 7, body: `${marker}\nflat` }]),
      marker,
    ),
    "7",
  );
  assert.equal(findCommentId("not json", marker), "");
});

test("survey-fish updates existing PR comment and respects fail-on-worse", () => {
  const files = new Map();
  const logs = [];
  const errors = [];
  const ghCalls = [];
  const host = {
    env: (name) =>
      ({
        FISHC: "fishc",
        INPUT_PATH: "app",
        INPUT_BASE: "abc123",
        INPUT_PR: "99",
        INPUT_COMMENT: "true",
        "INPUT_FAIL-ON-WORSE": "true",
        INPUT_TOKEN: "tok-123",
        GITHUB_REPOSITORY: "fishlang-dev/example",
        RUNNER_TEMP: "/tmp/rt",
        GITHUB_STEP_SUMMARY: "/gh/summary",
        GITHUB_OUTPUT: "/gh/output",
      })[name] ?? "",
    pid: () => 77,
    which: (cmd) => (cmd === "fishc" ? "/usr/local/bin/fishc" : ""),
    isExecutable: () => true,
    isDir: () => true,
    mkdir: () => {},
    rmrf: () => {},
    writeFile: (p, c) => files.set(p, c),
    appendFile: (p, c) => files.set(p, (files.get(p) ?? "") + c),
    exec: (cmd, args, ghToken) => {
      if (cmd === "git") return { status: 0, stdout: "", stderr: "" };
      if (cmd === "fishc" && args.includes("--json")) {
        return { status: 0, stdout: '{"grade":"A"}', stderr: "" };
      }
      if (cmd === "fishc" && args.includes("--compare")) {
        return {
          status: 1,
          stdout: "### fishc survey: grade A -> B\n",
          stderr: "fishc survey: worse than the baseline: score rose\n",
        };
      }
      if (cmd === "gh") {
        ghCalls.push({ args, ghToken });
        if (args.includes("--paginate")) {
          return {
            status: 0,
            stdout: JSON.stringify([
              [{ id: 555, body: "<!-- fishc-survey app -->\nold" }],
            ]),
            stderr: "",
          };
        }
        return { status: 0, stdout: "", stderr: "" };
      }
      return { status: 1, stdout: "", stderr: "unexpected" };
    },
    log: (m) => logs.push(m),
    error: (m) => errors.push(m),
  };

  const code = runSurvey(host);
  assert.equal(code, 1);
  assert.equal(
    errors[0],
    "::error::survey-fish: the survey is worse than the base branch",
  );
  assert.ok(files.get("/gh/summary").includes("- score rose\n"));
  assert.ok(files.get("/gh/output").includes("worse=true\n"));
  assert.equal(ghCalls.length, 2);
  assert.equal(ghCalls[0].ghToken, "tok-123");
  assert.deepEqual(ghCalls[1].args.slice(0, 3), [
    "api",
    "-X",
    "PATCH",
  ]);
  assert.equal(ghCalls[1].args[3], "repos/fishlang-dev/example/issues/comments/555");
});

test("survey-fish rejects dash-prefixed or whitespace INPUT_BASE before running git", () => {
  for (const badBase of ["--upload-pack=evil", "abc def", "abc\ndef"]) {
    const errors = [];
    let execCalled = false;
    const host = {
      env: (name) =>
        ({
          FISHC: "fishc",
          INPUT_PATH: "app",
          INPUT_BASE: badBase,
        })[name] ?? "",
      pid: () => 88,
      which: () => "/usr/local/bin/fishc",
      isExecutable: () => true,
      isDir: () => true,
      mkdir: () => {},
      rmrf: () => {},
      writeFile: () => {},
      appendFile: () => {},
      exec: () => {
        execCalled = true;
        return { status: 0, stdout: "", stderr: "" };
      },
      log: () => {},
      error: (m) => errors.push(m),
    };
    assert.equal(runSurvey(host), 1);
    assert.match(errors[0], /^::error::survey-fish: invalid base commit /);
    assert.equal(execCalled, false);
  }
});

test("survey-fish entrypoint compares real git commits using fishc", () => {
  const fishcBin = process.env.FISHC ?? join(REPO_ROOT, "build", "fishc");
  if (!existsSync(fishcBin)) return;

  const dir = mkdtempSync(join(tmpdir(), "survey-fish-e2e-"));
  try {
    const repo = join(dir, "repo");
    mkdirSync(join(repo, "app"), { recursive: true });
    writeFileSync(join(repo, "app", "a.ts"), "export const a = 1;\n", "utf8");

    const runGit = (args) => {
      const r = spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@t", ...args], {
        cwd: repo,
        encoding: "utf8",
      });
      assert.equal(r.status, 0, r.stderr);
      return r.stdout.trim();
    };

    runGit(["init", "-q"]);
    runGit(["add", "-A"]);
    runGit(["commit", "-qm", "base"]);
    writeFileSync(
      join(repo, "app", "a.ts"),
      'export const a = 1;\nexport const b = eval("2");\n',
      "utf8",
    );
    runGit(["commit", "-qam", "head"]);
    const baseSha = runGit(["rev-parse", "HEAD~1"]);

    const summary = join(dir, "summary");
    const output = join(dir, "output");
    const runAction = (path, failOnWorse) =>
      spawnSync(
        process.execPath,
        [join(REPO_ROOT, "survey-fish", "dist", "index.js")],
        {
          cwd: repo,
          env: {
            ...process.env,
            FISHC: fishcBin,
            INPUT_PATH: path,
            INPUT_BASE: baseSha,
            "INPUT_FAIL-ON-WORSE": failOnWorse,
            RUNNER_TEMP: dir,
            GITHUB_STEP_SUMMARY: summary,
            GITHUB_OUTPUT: output,
          },
          encoding: "utf8",
        },
      );

    const shown = runAction("app", "false");
    assert.equal(shown.status, 0, shown.stderr);
    const md = readFileSync(summary, "utf8");
    assert.ok(
      md.startsWith("<!-- fishc-survey app -->\n### fishc survey: grade A -> "),
      md,
    );
    assert.ok(md.includes("**Worse than the base branch:**"), md);
    assert.ok(md.includes("- the score rose from 0 to "), md);
    assert.ok(readFileSync(output, "utf8").includes("worse=true\n"));

    const gated = runAction("app", "true");
    assert.equal(gated.status, 1);
    assert.ok(gated.stderr.includes("worse than the base branch"), gated.stderr);

    mkdirSync(join(repo, "new"), { recursive: true });
    writeFileSync(
      join(repo, "new", "a.ts"),
      'export const a = 1;\nexport const b = eval("2");\n',
      "utf8",
    );
    const fresh = runAction("new", "true");
    assert.equal(fresh.status, 0, fresh.stderr);
    assert.ok(
      readFileSync(summary, "utf8").includes(
        "The base commit has no project at `new`",
      ),
    );

    const worktrees = runGit(["worktree", "list"]).split("\n");
    assert.equal(worktrees.length, 1);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
