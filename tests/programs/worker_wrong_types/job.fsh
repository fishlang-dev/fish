import type { WorkerChannel } from "std:worker";

export async function worker(parent: WorkerChannel<string, i64>): Promise<void> {
  parent.close();
}
