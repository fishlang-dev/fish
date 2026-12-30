// The programs in examples/, each built with the native fishc from its own package and run as a
// user would: the CLIs with arguments and input, the service in the background, asked over HTTP.
// A new example without a run here fails the first test.
import { spawnSync, spawn, type ChildProcess } from "std:child_process";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  cachedBuild,
  ran,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";

const SMOKED = ["greeter", "hello", "search", "wordcount"];

// Builds the example `name` into `dir` through the shared unit cache, failing the test on any output.
function built(name: string, dir: string): string {
  const run = cachedBuild(join(root(), "examples", name), {
    name,
    out: join(dir, name),
  });
  ran(
    { code: run.code, out: run.out, err: run.err },
    0,
    "",
    "",
    `building examples/${name}`,
  );
  return run.binary;
}

function exec(
  binary: string,
  args: string[],
  input: string = "",
): { code: i64; out: string; err: string } {
  const run = spawnSync(binary, args, { input });
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

test("every example is smoke-tested here", () => {
  let names: string[] = [];
  try {
    for (const e of readdirSync(join(root(), "examples"), {
      withFileTypes: true,
    }))
      if (e.isDirectory()) names.push(e.name);
  } catch (e) {
    assert(false, `can't list examples: ${e.message}`);
  }
  names.sort();
  same(names.join(" "), SMOKED.join(" "), "the examples");
});

test(
  "the hello, wordcount and search examples build and run",
  () => {
    const dir = scratch("fish-examples-");
    ran(exec(built("hello", dir), []), 0, "Hello from Fish!\n", "", "hello");
    ran(
      exec(
        built("wordcount", dir),
        [],
        "the cat and the hat\nThe end, the END.\n",
      ),
      0,
      "4 the\n2 end\n1 and\n1 cat\n1 hat\n",
      "",
      "wordcount",
    );
    const search = built("search", dir);
    try {
      writeFileSync(join(dir, "t.txt"), "alpha\nbeta fish\nfish gamma\n");
    } catch (e) {
      assert(false, e.message);
    }
    const file = join(dir, "t.txt");
    ran(
      exec(search, ["fish", file]),
      0,
      `${file}:2:beta fish\n${file}:3:fish gamma\n`,
      "",
      "search finding lines",
    );
    ran(exec(search, ["zzz", file]), 1, "", "", "search finding nothing");
    ran(
      exec(search, []),
      2,
      "",
      "usage: search <word> <file>...\n",
      "search with no arguments",
    );
    removed(dir);
  },
  { timeout: 600_000 },
);

function readOr(path: string): string {
  try {
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  } catch (_e) {
    return "";
  }
}

// The port the greeter's stderr names, or 0 when it never says it is listening.
async function listening(err: string): Promise<i64> {
  const said = "listening on http://127.0.0.1:";
  const deadline = performance.now() + 60000;
  while (performance.now() < deadline) {
    const seen = readOr(err);
    const at = seen.indexOf(said);
    if (at >= 0 && seen.indexOf("\n", at) > at)
      return (
        parseInt(
          seen.slice(at + (said.length as i64), seen.indexOf("\n", at)),
        ) ?? 0
      );
    await sleep(50);
  }
  return 0;
}

async function asked(port: i64): Promise<string> {
  try {
    const hello = await fetch(`http://127.0.0.1:${port}/hello/ada`);
    const greeting = await hello.text();
    const health = await fetch(`http://127.0.0.1:${port}/health`);
    const body = await health.text();
    return `${hello.status} ${greeting.trimEnd()}|${health.status} ${health.headers.get("content-type") ?? ""} ${body}`;
  } catch (e) {
    return `a request failed: ${e.message}`;
  }
}

test(
  "the greeter example serves a greeting and a health check",
  async () => {
    const dir = scratch("fish-examples-");
    const greeter = built("greeter", dir);
    const err = join(dir, "greeter.err");
    let child: ChildProcess | null = null;
    try {
      child = spawn(
        "sh",
        ["-c", `PORT=0 exec "$0" 2> ${JSON.stringify(err)}`, greeter],
        { stdio: "ignore" },
      );
    } catch (e) {
      assert(false, `can't run the greeter: ${e.message}`);
    }
    const port = await listening(err);
    let got = `never listened:\n${readOr(err)}`;
    if (port !== 0) got = await asked(port);
    if (child !== null) child!.kill("SIGTERM");
    same(got, '200 hello, ada|200 application/json {"ok":true}', "the answers");
    removed(dir);
  },
  { timeout: 600_000 },
);
