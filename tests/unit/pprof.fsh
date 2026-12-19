// std:pprof: a --heap-profile or --profile build serving its profiles in pprof's format, to a
// request bearing FISH_PPROF_TOKEN.
import { spawnSync } from "std:child_process";
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// A server asking itself for one profile and writing what it got to the file it is given.
function server(route: string, handler: string, path: string): string {
  return `import { cpuProfile, heapProfile } from "std:pprof";
import { writeFileSync } from "node:fs";

function burn(n: i64): i64 {
  let s: i64 = 1;
  for (let i: i64 = 0; i < n; i++) s = (s + ((i * 31) ^ (s >> 3))) & 0x7fffffff;
  return s;
}

async function busy(): Promise<i64> {
  let total: i64 = 0;
  for (let r: i64 = 0; r < 60; r++) {
    total = (total + burn(1000000)) & 0x7fffffff;
    await sleep(1);
  }
  return total;
}

async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("${route}", ${handler});
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let kept: u8[][] = [];
  for (let i = 0; i < 200; i++) kept.push(new Array(65536).fill(1 as u8));
  const work = spawn(busy());
  let headers = new Headers();
  headers.set("authorization", "Bearer t0k");
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "${path}", { headers });
  const bytes = await res.bytes();
  writeFileSync("got.pb", bytes);
  const done = await work;
  console.log(res.status, res.headers.get("content-type"), kept.length, done >= 0);
}
`;
}

test("pprof: a --heap-profile build serves a heap profile fishc heap diff reads", () => {
  const root = scratch("pprof-heap");
  try {
    const file = join(root, "main.fsh");
    const bin = join(root, "main");
    write(
      file,
      server("/debug/pprof/heap", "heapProfile", "/debug/pprof/heap"),
    );
    const built = fishc(root, ["build", file, "--heap-profile", "-o", bin]);
    assert(built.code === 0, `build failed:\n${built.err}`);
    const run = spawnSync(
      "env",
      ["FISH_PPROF_TOKEN=t0k", `FISH_HEAP_PROFILE=${join(root, "exit")}`, bin],
      { cwd: root },
    );
    assert(
      run.status === 0 &&
        text(run.stdout).trim() === "200 application/octet-stream 200 true",
      `run failed: ${text(run.stdout)}${text(run.stderr)}`,
    );
    const got = join(root, "got.pb");
    const diff = fishc(root, ["heap", "diff", got, got]);
    assert(diff.code === 0, `diff failed:\n${diff.err}`);
  } finally {
    removed(root);
  }
});

test("pprof: a --profile build serves the CPU samples of the seconds asked for", () => {
  const root = scratch("pprof-cpu");
  try {
    const file = join(root, "main.fsh");
    const bin = join(root, "main");
    write(
      file,
      server(
        "/debug/pprof/profile",
        "cpuProfile",
        "/debug/pprof/profile?seconds=1",
      ),
    );
    const built = fishc(root, ["build", file, "--profile", "-o", bin]);
    assert(built.code === 0, `build failed:\n${built.err}`);
    const run = spawnSync(
      "env",
      [
        "FISH_PPROF_TOKEN=t0k",
        `FISH_PROFILE=${join(root, "exit.folded")}`,
        bin,
      ],
      { cwd: root },
    );
    assert(
      run.status === 0 &&
        text(run.stdout).trim() === "200 application/octet-stream 200 true",
      `run failed: ${text(run.stdout)}${text(run.stderr)}`,
    );
    let strings = "";
    try {
      strings = readFileSync(join(root, "got.pb"), "utf8");
    } catch (e) {
      assert(false, `no profile: ${e.message}`);
    }
    assert(
      strings.includes("samples") &&
        strings.includes("nanoseconds") &&
        strings.includes("burn"),
      `not a CPU profile naming burn: ${strings.length} characters`,
    );
  } finally {
    removed(root);
  }
});
