// expect: 1 1
// A dependency stating no capabilities may have an actor.
import { Counter } from "counts";

async function main(): Promise<void> {
  const c = new Counter();
  const first = await c.inc();
  await c.reset();
  console.log(first, await c.inc());
}
