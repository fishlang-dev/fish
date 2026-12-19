// std:env's loadEnv<T>(): a .env file in the working directory read as dotenv reads it, under the
// process's own variables.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { loadEnv } from "std:env";
type Config = { PLAIN: string; SPACED: string; HASHED: string; LINES: string; MULTI: string; TICKED: string; EMPTY: string; COLON: string; PORT: u16; WON: string };
function main() {
  const c = loadEnv<Config>();
  console.log(JSON.stringify([c.PLAIN, c.SPACED, c.HASHED, c.LINES, c.MULTI, c.TICKED, c.EMPTY, c.COLON, String(c.PORT), c.WON]));
}
`;

const DOTENV = `# a comment
PLAIN=plain
export SPACED = two words # trailing comment
HASHED='single # kept'
LINES="a\\nb"
MULTI="first
second"
TICKED=\`tick\`
EMPTY=
not a variable line
COLON: colon
PORT=1
WON=file
PORT=8080
`;

test("loadEnv reads .env as dotenv does, the process's variables winning", () => {
  const dir = scratch("fish-load-env-");
  const out = built(dir, "main", PROGRAM);
  try {
    writeFileSync(join(dir, ".env"), DOTENV);
  } catch (e) {
    assert(false, `can't write .env: ${e.message}`);
  }
  const run = spawnSync("env", ["-i", "WON=process", out], { cwd: dir });
  same(text(run.stderr), "", "stderr");
  same(
    text(run.stdout),
    JSON.stringify([
      "plain",
      "two words",
      "single # kept",
      "a\nb",
      "first\nsecond",
      "tick",
      "",
      "colon",
      "8080",
      "process",
    ]) + "\n",
    "stdout",
  );
  removed(dir);
});

test("loadEnv with no .env reads the process's variables alone", () => {
  const dir = scratch("fish-load-env-");
  const out = built(
    dir,
    "main",
    `import { loadEnv } from "std:env";
function main() {
  console.log(loadEnv<{ ONLY: string; GONE?: string }>().ONLY);
}
`,
  );
  const run = spawnSync("env", ["-i", "ONLY=here", out], { cwd: dir });
  same(text(run.stdout), "here\n", "stdout");
  const missing = spawnSync("env", ["-i", out], { cwd: dir });
  same(
    text(missing.stderr),
    "error: invalid environment\n  ONLY: missing\n",
    "stderr with ONLY unset",
  );
  assert(
    missing.status === 1,
    `exit ${missing.status === null ? "none" : String(missing.status!)}`,
  );
  removed(dir);
});
