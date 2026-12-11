import type { WorkerChannel } from "std:worker";

export async function worker(parent: WorkerChannel<i64, i64>): Promise<void> {
  parent.close();
}
