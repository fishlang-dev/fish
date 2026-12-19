// expect: 49
// expect: 144
// expect: closed after a crash: true
// expect: crashed worker's exit: 101
// expect: 9
// expect: closed worker's exit: 0
// expect: killed worker's exit: 143
// A worker squares numbers in a child process, typed both ways. One that panics ends its own process
// alone: the parent's receive gives null and the exit code says why, and the parent goes on to
// spawn more, one closed and one killed.
import { spawnWorker } from "std:worker";
import type { Job, Result } from "./job.fsh";

async function main(): Promise<void> throws IoError | JsonError {
  let first = await spawnWorker<Job, Result>("./job.fsh");
  for (const n of [7, 12]) {
    await first.send({ n });
    const r = await first.receive();
    if (r !== null) console.log(r.square);
  }
  await first.send({ n: -1 });
  const gone = await first.receive();
  console.log("closed after a crash:", gone === null);
  console.log("crashed worker's exit:", await first.exited);

  let second = await spawnWorker<Job, Result>("./job.fsh");
  await second.send({ n: 3 });
  const r = await second.receive();
  if (r !== null) console.log(r.square);
  second.close();
  console.log("closed worker's exit:", await second.exited);

  let third = await spawnWorker<Job, Result>("./job.fsh");
  third.kill();
  console.log("killed worker's exit:", await third.exited);
}
