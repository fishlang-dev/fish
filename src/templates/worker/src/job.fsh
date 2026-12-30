import type { WorkerChannel } from "std:worker";

export type Job = { id: i64; text: string };
export type Result = { id: i64; words: i64; bytes: i64 };

export function analyze(job: Ref<Job>): Result {
  let words: i64 = 0;
  let inWord = false;
  const bytes = new TextEncoder().encode(job.text);
  for (const b of bytes) {
    const space = b === 32 || b === 9 || b === 10 || b === 13;
    if (!space && !inWord) {
      words++;
      inWord = true;
    } else if (space) {
      inWord = false;
    }
  }
  return { id: job.id, words, bytes: bytes.length as i64 };
}

export async function worker(
  parent: WorkerChannel<Result, Job>,
): Promise<void> {
  try {
    while (true) {
      const job = await parent.receive();
      if (job === null) return;
      await parent.send(analyze(job));
    }
  } catch (e) {
    console.error("worker failed:", e.message);
  }
}
