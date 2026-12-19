// case: worker_path_not_literal
// error: 'spawnWorker' takes its module's path as a string literal
// The worker's module is compiled into the program, so its path is known while compiling.
import { spawnWorker } from "std:worker";

async function main(): Promise<void> throws IoError {
  const path = "./job.fsh";
  const w = await spawnWorker<i64, i64>(path);
}
// case: worker_missing_module
// error: can't find the file './nowhere.fsh' imports from
import { spawnWorker } from "std:worker";

async function main(): Promise<void> throws IoError {
  const w = await spawnWorker<i64, i64>("./nowhere.fsh");
}
