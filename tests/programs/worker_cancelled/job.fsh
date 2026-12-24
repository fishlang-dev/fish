import type { WorkerChannel } from "std:worker";

// Reads nothing until its parent has given up on a first message, then answers each with its length.
export async function worker(parent: WorkerChannel<i64, string>): Promise<void> {
  try {
    await sleep(500);
    while (true) {
      const text = await parent.receive();
      if (text === null) return;
      await parent.send(text.length as i64);
    }
  } catch (e) {
    console.error("worker failed:", e.message);
  }
}
