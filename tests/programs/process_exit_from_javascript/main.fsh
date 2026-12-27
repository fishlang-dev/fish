// expect: listener 4
// expect: released
// panic: in a listener
// A listener that panics is unwound, its drops run, though a package's JavaScript called
// process.exit(): the unwind never reaches the engine's frames.
import { stop } from "stopper";

class Held {
  [Symbol.dispose](): void {
    console.log("released");
  }
}

async function main(): Promise<void> {
  process.on("exit", (code) => {
    using held = new Held();
    console.log("listener", code);
    panic("in a listener");
  });
  await sleep(1);
  stop();
}
