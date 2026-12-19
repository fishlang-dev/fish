// error: so 'main' must be async
// A spawned process runs its worker from the start of main, which a synchronous main can't await.
import { spawnWorker } from "std:worker";

function main() {
  const w = spawnWorker<i64, i64>("./job.fsh");
}
