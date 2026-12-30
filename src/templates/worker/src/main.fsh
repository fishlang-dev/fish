import { spawnWorker } from "std:worker";
import type { Job, Result } from "./job.fsh";

async function main(): Promise<void> throws IoError | JsonError {
  let worker = await spawnWorker<Job, Result>("./job.fsh");
  const jobs: Job[] = [
    { id: 1, text: "hello from {{name}}" },
    { id: 2, text: "isolated work over a typed channel" },
  ];
  for (const job of jobs) {
    await worker.send(job.clone());
    const result = await worker.receive();
    if (result !== null)
      console.log(
        `job ${result.id}: ${result.words} words, ${result.bytes} bytes`,
      );
  }
  worker.close();
  const code = await worker.exited;
  if (code !== 0) console.error(`worker exited with status ${code}`);
}
