// std:services against real runtimes: a Docker Postgres when Docker answers and postgres:18-alpine
// is already present (so nothing is pulled), and a local initdb cluster. Each run checks the
// service answered and that nothing it started is left, after a drop and after a panic.
// tests/programs/services.fsh covers the refusals that need no runtime.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { postgres, ServiceError } from "std:services";
import { Pool, PostgresError, RowError } from "std:postgres";

async function main(): Promise<void> throws IoError | ServiceError | AbortError | TypeError | PostgresError | RowError {
  const runtime: "docker" | "local" = process.argv[2] === "local" ? "local" : "docker";
  const pg = await postgres({ runtime: runtime });
  console.log("pid", process.pid);
  const pool = await Pool.connect(pg.url);
  const row = await pool.queryOne<{ n: i64 }>("SELECT 1 + 1 AS n");
  if (row !== null) console.log("n", row.n);
  if (process.argv[3] === "panic") panic("on purpose");
}
`;

function sh(script: string): string {
  return text(spawnSync("sh", ["-c", script]).stdout).trim();
}

// What of the program's is still running: its containers, or a postgres serving a fish-services
// directory, by the pid it printed.
function leftOver(stdout: string, runtime: string): string {
  let pid = "";
  for (const line of stdout.split("\n"))
    if (line.startsWith("pid ")) pid = line.slice(4);
  if (pid === "") return "no pid printed";
  if (runtime === "docker")
    return sh(`docker ps -aq --filter label=fish.services=${pid}`);
  return sh("pgrep -f 'postgres -D .*fish-services' || true");
}

// Waits up to five seconds for the watchdog, which polls once a second, to stop what's left.
function settled(stdout: string, runtime: string): string {
  let left = leftOver(stdout, runtime);
  for (let i = 0; i < 50 && left !== ""; i++) {
    spawnSync("sleep", ["0.1"]);
    left = leftOver(stdout, runtime);
  }
  return left;
}

function check(runtime: string): void {
  const tmp = scratch("fish-services-test-");
  const binary = built(tmp, "svc", PROGRAM);
  const dropped = spawnSync(binary, [runtime, "drop"]);
  const out = text(dropped.stdout);
  same(
    out
      .split("\n")
      .filter((l) => !l.startsWith("pid "))
      .join("\n"),
    "n 2\n",
    "the program's output",
  );
  same(leftOver(out, runtime), "", "what the dropped service left running");
  const panicked = spawnSync(binary, [runtime, "panic"]);
  removed(tmp);
  assert(
    panicked.status === 101,
    `the panicking program exited ${panicked.status ?? -1}`,
  );
  same(
    settled(text(panicked.stdout), runtime),
    "",
    "what the panicked program's service left running",
  );
}

test(
  "a Docker Postgres answers, and is gone once dropped and after a panic",
  () => {
    if (
      spawnSync("sh", [
        "-c",
        "docker info >/dev/null 2>&1 && docker image inspect postgres:18-alpine >/dev/null 2>&1",
      ]).status !== 0
    )
      skip(
        "Docker isn't reachable, or postgres:18-alpine isn't present to run without pulling",
      );
    check("docker");
  },
  { timeout: 180_000 },
);

test(
  "a local Postgres answers, and is gone once dropped and after a panic",
  () => {
    if (spawnSync("sh", ["-c", "command -v initdb"]).status !== 0)
      skip("no initdb on PATH");
    check("local");
  },
  { timeout: 180_000 },
);
