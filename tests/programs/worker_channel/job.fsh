import type { WorkerChannel } from "std:worker";

export type Job = { n: i64 };
export type Result = { square: i64 };

// Squares each number it is sent until the parent closes the channel; -1 divides by zero, a panic
// that ends this process and no other.
export async function worker(parent: WorkerChannel<Result, Job>): Promise<void> {
  try {
    while (true) {
      const job = await parent.receive();
      if (job === null) return;
      const divisor = job.n + 1;
      await parent.send({ square: (job.n * job.n * divisor) / divisor });
    }
  } catch (e) {
    console.error("worker failed:", e.message);
  }
}
