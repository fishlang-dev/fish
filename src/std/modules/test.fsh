import { env } from "std:process";
import { inspect } from "std:util";

// How many snapshots this process has matched. Each test runs in a process of its own, so a test's
// snapshots are numbered from 1, as Jest numbers them.
const matched = new Atomic(0);

// A value to check, as Jest's and Bun's expect give it. Each matcher panics when the value doesn't
// match, or with `.not` before it when it does. A generic class's methods are checked for each type
// it is given, and a matcher needs the value's own `===`, `>` or call, which a function's value or a
// class's may not have. So each matcher is checked at its call, as a call of one of the `__` methods
// below given functions written there, where the value's type is known, and none of them uses the
// value but through those functions.
export class Expectation<T> {
  value: T;
  negated: boolean = false;

  constructor(value: T) {
    this.value = value;
  }

  // `expect(x).not.toBe(y)` is checked as `expect(x).__negated().toBe(y)`, so `not` is read only
  // before a matcher.
  get not(): Expectation<T> {
    return panic(
      "'not' is written before a matcher, as in 'expect(x).not.toBe(y)'",
    );
  }

  toBe(_expected: T): void {}
  toEqual(_expected: T): void {}
  toStrictEqual(_expected: T): void {}
  toBeGreaterThan(_expected: T): void {}
  toBeGreaterThanOrEqual(_expected: T): void {}
  toBeLessThan(_expected: T): void {}
  toBeLessThanOrEqual(_expected: T): void {}
  toBeCloseTo(_expected: T, _digits?: i64): void {}
  toContain<E>(_expected: E): void {}
  toHaveLength(_expected: i64): void {}
  toMatch<E>(_expected: E): void {}
  toBeNull(): void {}
  toBeUndefined(): void {}
  toBeDefined(): void {}
  toThrow(_expected?: string): void {}
  toMatchSnapshot(): void {}

  __negated(this: Own<this>): Expectation<T> {
    this.negated = !this.negated;
    return this;
  }

  // A value as inspect shows it, called by the functions a matcher's call is given.
  __shown<V>(value: Ref<V>): string {
    return inspect(value);
  }

  // A comparison with an expected value of the same type; `sign` leads the expected value shown,
  // and `call` is the matcher as a message shows it.
  __compared(
    expected: T,
    pass: (value: Ref<T>, expected: Ref<T>) => boolean,
    show: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
    call: string,
    sign: string,
  ): void {
    if (pass(this.value, expected) !== this.negated) return;
    this.#failed(
      call,
      `${sign}${show(this, expected)}`,
      show(this, this.value),
    );
  }

  // A check against an expected value of another type, such as an element or a length.
  __matched<E>(
    expected: E,
    pass: (value: Ref<T>, expected: E) => boolean,
    show: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
    call: string,
  ): void {
    const shown = inspect(expected);
    if (pass(this.value, expected) !== this.negated) return;
    this.#failed(call, shown, show(this, this.value));
  }

  // A check of the value alone; `expected` is what the matcher was given, as written.
  __satisfied(
    pass: (value: Ref<T>) => boolean,
    show: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
    call: string,
    expected: string,
  ): void {
    if (pass(this.value) !== this.negated) return;
    this.#failed(call, expected, show(this, this.value));
  }

  // toThrow's check, its value a function, which can't be shown.
  __thrown(pass: (value: Ref<T>) => boolean, expected: string): void {
    if (pass(this.value) !== this.negated) return;
    panic(
      `expect(received).${this.negated ? "not." : ""}toThrow(${expected})\n\n${this.negated ? "Received function threw" : "Received function did not throw"}${expected === "" ? "" : ` an error matching ${expected}`}`,
    );
  }

  #failed(call: string, expected: string, received: string): void {
    panic(
      `expect(received).${this.negated ? "not." : ""}${call}\n\nExpected: ${this.negated ? "not " : ""}${expected}\nReceived: ${received}`,
    );
  }

  // toMatchSnapshot's check: passes when the value, as `show` shows it, is the one stored for this
  // snapshot, or when none is stored yet. 'fishc test' gives the test a directory holding `<n>.snap`
  // for each stored value and reads back the `<n>.received` written here, so only the runner touches
  // the snapshot file. The file calls are std's own rather than std:fs's, so an async test making
  // them isn't warned of blocking its thread: a test's run is its process's only work.
  __snapshot(show: (x: Ref<Expectation<T>>, value: Ref<T>) => string): void {
    const dir = env("FISH_SNAPSHOT_DIR") ?? "";
    if (dir === "")
      panic(
        "toMatchSnapshot compares with the snapshots 'fishc test' keeps, so it runs in a test that 'fishc test' runs",
      );
    const n = matched.add(1) + 1;
    const received = show(this, this.value);
    const stored = `${dir}/${n}.snap`;
    let expected: string | null = null;
    try {
      fileWriteSync(`${dir}/${n}.received`, new TextEncoder().encode(received));
      if (env("FISH_SNAPSHOT_UPDATE") !== "1" && pathExists(stored))
        expected = new TextDecoder().decode(fileReadSync(stored));
    } catch (e) {
      panic(`snapshot ${n} couldn't be read or written: ${e.message}`);
    }
    if (expected === null || expected === received) return;
    panic(
      `snapshot ${n} doesn't match the one stored; run 'fishc test --update' to store the new one\n${lines("-", expected)}${lines("+", received)}`.trimEnd(),
    );
  }
}

export function expect<T>(value: T): Expectation<T> {
  return new Expectation(value);
}

function lines(mark: string, text: string): string {
  return text
    .split("\n")
    .map((line) => `${mark} ${line}\n`)
    .join("");
}
