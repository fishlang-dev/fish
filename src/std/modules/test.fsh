import { env } from "std:process";
import { inspect } from "std:util";

// How many snapshots this process has matched. Each test runs in a process of its own, so a test's
// snapshots are numbered from 1, as Jest numbers them.
const matched = new Atomic(0);

// A value to check, as Jest's and Bun's expect give it.
export class Expectation<T> {
  value: T;

  constructor(value: T) {
    this.value = value;
  }

  // Passes when the value, as inspect shows it, is the one stored for this snapshot, or when none is
  // stored yet. 'fishc test' gives the test a directory holding `<n>.snap` for each stored value and
  // reads back the `<n>.received` written here, so only the runner touches the snapshot file. The
  // file calls are std's own rather than std:fs's, so an async test making them isn't warned of
  // blocking its thread: a test's run is its process's only work.
  toMatchSnapshot(): void {
    const dir = env("FISH_SNAPSHOT_DIR") ?? "";
    if (dir === "") panic("toMatchSnapshot compares with the snapshots 'fishc test' keeps, so it runs in a test that 'fishc test' runs");
    const n = matched.add(1) + 1;
    const received = inspect(this.value);
    const stored = `${dir}/${n}.snap`;
    let expected: string | null = null;
    try {
      fileWriteSync(`${dir}/${n}.received`, new TextEncoder().encode(received));
      if (env("FISH_SNAPSHOT_UPDATE") !== "1" && pathExists(stored)) expected = new TextDecoder().decode(fileReadSync(stored));
    } catch (e) {
      panic(`snapshot ${n} couldn't be read or written: ${e.message}`);
    }
    if (expected === null || expected === received) return;
    panic(`snapshot ${n} doesn't match the one stored; run 'fishc test --update' to store the new one\n${lines("-", expected)}${lines("+", received)}`.trimEnd());
  }
}

export function expect<T>(value: T): Expectation<T> {
  return new Expectation(value);
}

function lines(mark: string, text: string): string {
  return text.split("\n").map((line) => `${mark} ${line}\n`).join("");
}
