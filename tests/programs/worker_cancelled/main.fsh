// expect: send: gave up
// expect: send: sent
// expect: 4000000
// expect: 2
// expect: 3
// expect: send: gave up
// expect: worker ended: 0
// expect: send after close: the worker channel is closed
// expect: send: gave up
// expect: dropped worker ended: 0
// A send to a worker dropped part way, as one losing a race with a timeout is, still finishes its
// message, so the next one is read whole; closing or dropping the channel ends one that never can.
import { spawnWorker, Worker } from "std:worker";

async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "gave up";
}

async function send<R>(w: Mut<Worker<string, R>>, text: string): Promise<string> {
  try {
    await w.send(text);
    return "sent";
  } catch (e) {
    return e.message;
  }
}

async function ended(exited: Promise<i64>): Promise<string> {
  return String(await exited);
}

async function dropped(): Promise<Promise<i64>> throws IoError {
  let w = await spawnWorker<string, string>("./deaf.fsh");
  console.log("send:", await Promise.race([send(w, "x".repeat(4000000)), late(100)]));
  return w.exited;
}

async function main(): Promise<void> throws IoError | JsonError {
  let w = await spawnWorker<string, i64>("./job.fsh");
  console.log("send:", await Promise.race([send(w, "x".repeat(4000000)), late(100)]));
  console.log("send:", await send(w, "hi"));
  await w.send("you");
  for (let i = 0; i < 3; i++) console.log((await w.receive()) ?? -1);

  let deaf = await spawnWorker<string, string>("./deaf.fsh");
  console.log("send:", await Promise.race([send(deaf, "x".repeat(4000000)), late(100)]));
  deaf.close();
  console.log("worker ended:", await Promise.race([ended(deaf.exited), late(5000)]));
  console.log("send after close:", await send(deaf, "hi"));
  console.log("dropped worker ended:", await Promise.race([ended(await dropped()), late(5000)]));
}
