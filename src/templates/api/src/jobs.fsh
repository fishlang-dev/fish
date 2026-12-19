import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

export const WELCOME = "welcome";

// Runs the background jobs as they come due, forever; the queue lives in the app's database.
export async function work(
  db: Database,
): Promise<void> throws SqliteError | RowError | TypeError {
  const queue = await SqliteQueue.open(db);
  while (true) {
    const job = await queue.claim(WELCOME);
    if (job === null) {
      await sleep(1000);
      continue;
    }
    console.log(`sending the welcome email to ${job.payload}`);
    await queue.complete(job);
  }
}
