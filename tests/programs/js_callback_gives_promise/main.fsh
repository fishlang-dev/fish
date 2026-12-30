// A callback given to JS that gives a Promise is started, and what it throws first goes to JS.
// expect: caught early
// expect: ran
// expect: worked
import { run } from "runs";

async function work(): Promise<void> {
  await sleep(1);
  console.log("worked");
}

async function main(): Promise<void> throws Error | JsError {
  const late = [1].length > 5;
  const given = (early: boolean) =>
    run(() => {
      if (early) throw new Error("early");
      return work();
    });
  console.log(given(!late));
  console.log(given(late));
}
