// FISH_WORKERS: how many worker threads the async runtime runs tasks on.
// case: workers_env
// expect: 1 ran 10
// expect: 3 ran 10
// expect: 0 101 refused
// expect: two 101 refused
// expect: -2 101 refused
async function part(n: i64): Promise<i64> {
  await yieldNow();
  return n;
}

async function main(): Promise<void> throws IoError {
  if (process.env.WORKERS_CHILD === "1") {
    let handles: JoinHandle<i64>[] = [];
    for (let i = 1; i <= 4; i++) handles.push(spawn(part(i)));
    let total = 0;
    while (handles.length > 0) {
      const h = handles.pop()!;
      const got = await h;
      total += got;
    }
    console.log("ran", total);
    return;
  }
  for (const given of ["1", "3", "0", "two", "-2"]) {
    const r = Bun.spawnSync([process.execPath], { env: { WORKERS_CHILD: "1", FISH_WORKERS: given } });
    const out = new TextDecoder().decode(r.stdout).trim();
    const err = new TextDecoder().decode(r.stderr);
    if (r.exitCode === 0) console.log(given, out);
    else if (err.includes("FISH_WORKERS must be a whole number of worker threads, at least 1, not '" + given + "'")) console.log(given, r.exitCode ?? -1, "refused");
    else console.log(given, "failed", err);
  }
}
