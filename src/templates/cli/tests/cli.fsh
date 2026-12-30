import { formatGreeting, type Options } from "../src/format.fsh";

test("default greeting addresses the world once", () => {
  const options: Options = {
    name: undefined,
    count: undefined,
    shout: false,
    positionals: [],
  };
  const out = formatGreeting(options);
  assert(out === "Hello, world!", `got: ${out}`);
});

test("shout, count and positional words are applied", () => {
  const options: Options = {
    name: "Fish",
    count: 2 as u16,
    shout: true,
    positionals: ["welcome", "aboard"],
  };
  const out = formatGreeting(options);
  assert(
    out === "HELLO, FISH! WELCOME ABOARD\nHELLO, FISH! WELCOME ABOARD",
    `got: ${out}`,
  );
});
