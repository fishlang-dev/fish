// error: WorkerChannel
// The worker's channel sends strings, so a parent receiving numbers from it is refused.
import { spawnWorker } from "std:worker";

async function main(): Promise<void> throws IoError {
  const w = await spawnWorker<i64, i64>("./job.fsh");
}
