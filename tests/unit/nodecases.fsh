// Node's own test cases for path, util.format, util.inspect, os and url, run against std. The
// tables in tests/fixtures/node were taken from Node v24.10.0's tests: each case a Fish expression
// giving a string, and the string Node's test holds the same call to. os is checked here, from the
// cases its test makes of the environment and of the machine.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { built, read, removed, root, same, scratch, text } from "./support.fsh";

type Case = { call: string; expected: string };
type Left = { call: string; expected: string; why: string };
type Table = { source: string; cases: Case[]; left: Left[] };

function table(name: string): Case[] {
  try {
    return JSON.parse<Table>(
      read(join(root(), "tests", "fixtures", "node", `${name}.json`)),
    ).cases;
  } catch (e) {
    assert(false, `can't read the ${name} table: ${e.message}`);
    return [];
  }
}

// Builds the table's calls into one program after `prelude`, runs it in /usr, against which the
// tables' relative paths were resolved, and fails with each case whose string isn't Node's.
function check(name: string, prelude: string, throwing: boolean): void {
  const tmp = scratch("fish-nodecases-");
  const cases = table(name);
  assert(cases.length > 0, `the ${name} table is empty`);
  const calls = cases
    .map((c) => `  console.log(JSON.stringify(${c.call}));`)
    .join("\n");
  const out = built(
    tmp,
    name,
    `${prelude}\nfunction main()${throwing ? ": void throws TypeError" : ""} {\n${calls}\n}\n`,
  );
  const run = spawnSync(out, [], { cwd: "/usr" });
  same(text(run.stderr), "", `${name}'s stderr`);
  const lines = text(run.stdout).split("\n");
  let wrong: string[] = [];
  for (let i: usize = 0; i < cases.length; i++) {
    const want = JSON.stringify(cases[i].expected);
    const got = i < lines.length ? lines[i] : "(nothing)";
    if (got !== want)
      wrong.push(`${cases[i].call}\n  expected ${want}\n  got      ${got}`);
  }
  assert(
    wrong.length === 0,
    `${wrong.length} of ${cases.length} ${name} cases differ from Node's:\n${wrong.join("\n")}`,
  );
  removed(tmp);
}

test(
  "path gives what Node's path tests hold path.posix to",
  () => {
    check(
      "path",
      `import { join, normalize, dirname, basename, extname, relative, resolve, parse, format, isAbsolute, matchesGlob, type ParsedPath } from "node:path";
function parts(p: ParsedPath): string {
  return JSON.stringify([p.root, p.dir, p.base, p.ext, p.name]);
}`,
      false,
    );
  },
  { timeout: 60_000 },
);

test(
  "node:url's file URL and domain functions give what Node's url tests hold them to",
  () => {
    check(
      "url",
      `import { fileURLToPath, pathToFileURL, domainToASCII, domainToUnicode } from "node:url";
function toPath(u: string | URL): string {
  try {
    return fileURLToPath(u);
  } catch (_e) {
    return "throws";
  }
}`,
      true,
    );
  },
  { timeout: 60_000 },
);

test(
  "util.format gives what Node's format tests hold it to",
  () => {
    check("format", `import { format } from "node:util";`, false);
  },
  { timeout: 60_000 },
);

test(
  "util.inspect gives what Node's inspect tests hold it to",
  () => {
    check("inspect", `import { inspect } from "node:util";`, false);
  },
  { timeout: 60_000 },
);

function osProgram(dir: string): string {
  return built(
    dir,
    "os",
    `import os from "node:os";
function main() {
  console.log(os.tmpdir());
  console.log(os.homedir());
  const user = os.userInfo();
  const checks: [string, boolean][] = [
    ["endianness", os.endianness() === "LE" || os.endianness() === "BE"],
    ["hostname", os.hostname().length > 0],
    ["uptime", os.uptime() > 0],
    ["cpus", os.cpus().length > 0],
    ["type", os.type().length > 0],
    ["release", os.release().length > 0],
    ["platform", os.platform().length > 0],
    ["arch", os.arch().length > 0],
    ["loadavg", os.loadavg().length > 0],
    ["freemem", os.freemem() > 0],
    ["totalmem", os.totalmem() > 0],
    ["EOL", os.EOL === "\\n"],
    ["homedir", os.homedir().includes("/")],
    ["userInfo shell", user.shell.length === 0 || user.shell.includes("/")],
    ["userInfo homedir", user.homedir.includes("/")],
    ["devNull", os.devNull === "/dev/null"],
    ["availableParallelism", os.availableParallelism() > 0],
  ];
  for (const [name, held] of checks) console.log(name, held);
}
`,
  );
}

// The program's lines run under `env` with `vars`.
function osLines(out: string, vars: string[]): string[] {
  let args = vars.clone();
  args.push(out);
  return text(spawnSync("env", args).stdout).split("\n");
}

test(
  "os says what Node's os test holds it to of this machine",
  () => {
    const dir = scratch("fish-nodecases-");
    const lines = osLines(osProgram(dir), []);
    let failed: string[] = [];
    for (const line of lines.slice(2))
      if (line.length > 0 && !line.endsWith(" true")) failed.push(line);
    assert(
      lines.length > 18 && failed.length === 0,
      `checks that didn't hold:\n${failed.join("\n")}\n${lines.join("\n")}`,
    );
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "tmpdir and homedir read the environment as Node's os test holds them to",
  () => {
    const dir = scratch("fish-nodecases-");
    const out = osProgram(dir);
    // Node's test sets TMPDIR, TMP and TEMP, then empties or changes one at a time.
    const tmp: [string[], string][] = [
      [["TMPDIR=/tmpdir", "TMP=/tmp", "TEMP=/temp"], "/tmpdir"],
      [["TMPDIR=", "TMP=/tmp", "TEMP=/temp"], "/tmp"],
      [["TMPDIR=", "TMP=", "TEMP=/temp"], "/temp"],
      [["TMPDIR=", "TMP=", "TEMP="], "/tmp"],
      [["TMPDIR=/tmpdir/", "TMP=", "TEMP="], "/tmpdir"],
      [["TMPDIR=/tmpdir\\", "TMP=", "TEMP="], "/tmpdir\\"],
      [["TMPDIR=/", "TMP=", "TEMP="], "/"],
    ];
    for (const [vars, want] of tmp)
      same(
        osLines(out, vars.clone())[0]!,
        want,
        `tmpdir with ${vars.join(" ")}`,
      );
    same(
      osLines(out, ["HOME=/home/fish"])[1]!,
      "/home/fish",
      "homedir with HOME set",
    );
    assert(
      osLines(out, ["-u", "HOME"])[1]!.includes("/"),
      "homedir with HOME unset has no '/'",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
