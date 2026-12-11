// `fishc build --trace-runtime`: the async runtime's spawns, polls, wakeups and socket waits
// written at exit as Chrome's Trace Event JSON.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, read, removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

const SERVING = `async function serveOne(listener: TcpListener): Promise<i64> throws IoError {
  const conn = await listener.accept();
  const got = await conn.read(10);
  return got.length as i64;
}

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const served = spawn(serveOne(listener));
  await sleep(20);
  const c = await TcpStream.connect("127.0.0.1", port);
  let bytes: u8[] = [1, 2, 3];
  await c.write(bytes);
  const n = await served;
  console.log("read", n);
}
`;

test("trace runtime: spawns, polls, wakes and socket waits as Trace Event JSON", () => {
  const root = scratch("trace-runtime");
  try {
    const file = join(root, "main.fsh");
    const bin = join(root, "main");
    const trace = join(root, "trace.json");
    write(file, SERVING);
    const built = fishc(root, ["build", file, "--trace-runtime", "-o", bin]);
    assert(built.code === 0, `build failed:\n${built.err}`);
    const run = spawnSync("env", [`FISH_TRACE_RUNTIME=${trace}`, bin], {
      cwd: root,
    });
    const err = text(run.stderr);
    assert(
      run.status === 0 && text(run.stdout) === "read 3\n",
      `run failed: ${err}`,
    );
    assert(
      err.startsWith("fish trace: ") &&
        err.includes(` events written to ${trace}`),
      err,
    );
    const json = read(trace);
    assert(
      json.startsWith('{"traceEvents":[\n') &&
        json.endsWith('\n],"displayTimeUnit":"ms"}\n'),
      json,
    );
    for (const want of [
      '"cat":"spawn"',
      '"cat":"poll"',
      '"cat":"wake"',
      '"cat":"task"',
      '"name":"serveOne"',
      '"result":"ready"',
      '"cat":"io"',
      '"name":"read fd ',
      '"ended":"ready"',
      '"args":{"name":"main"}',
      '"args":{"name":"reactor"}',
    ]) {
      assert(json.includes(want), `no ${want} in the trace:\n${json}`);
    }
  } finally {
    removed(root);
  }
});

test("trace runtime: refused beside --profile, --heap-profile and --lib", () => {
  const root = scratch("trace-runtime-flags");
  try {
    const file = join(root, "main.fsh");
    write(file, "function main() {}\n");
    const profile = fishc(root, [
      "build",
      file,
      "--trace-runtime",
      "--profile",
    ]);
    assert(
      profile.code === 2 &&
        profile.err.includes(
          "'--trace-runtime' and '--profile' each instrument",
        ),
      profile.err,
    );
    const heap = fishc(root, [
      "run",
      file,
      "--trace-runtime",
      "--heap-profile",
    ]);
    assert(
      heap.code === 2 &&
        heap.err.includes(
          "'--trace-runtime' and '--heap-profile' each instrument",
        ),
      heap.err,
    );
    const lib = fishc(root, ["build", file, "--trace-runtime", "--lib"]);
    assert(
      lib.code === 2 &&
        lib.err.includes("'--trace-runtime' can't build a library"),
      lib.err,
    );
  } finally {
    removed(root);
  }
});
