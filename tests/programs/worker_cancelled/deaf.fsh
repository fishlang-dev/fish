import type { WorkerChannel } from "std:worker";

// Sends more than its parent reads and never reads itself.
export async function worker(parent: WorkerChannel<string, string>): Promise<void> {
  try {
    await parent.send("x".repeat(4000000));
  } catch (_e) {
    return;
  }
}
