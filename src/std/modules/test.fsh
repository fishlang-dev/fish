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
  toHaveBeenCalled(): void {}
  toHaveBeenCalledTimes(_expected: i64): void {}
  toHaveBeenCalledWith(..._expected: unknown[]): void {}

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

  // Mock call count and argument matchers.
  __called(count: (value: Ref<T>) => usize): void {
    const n = count(this.value);
    if ((n > 0) !== this.negated) return;
    panic(
      `expect(received).${this.negated ? "not." : ""}toHaveBeenCalled()\n\nExpected number of calls: ${this.negated ? "0" : ">= 1"}\nReceived number of calls: ${n}`,
    );
  }

  __calledTimes(expected: i64, count: (value: Ref<T>) => usize): void {
    const n = count(this.value) as i64;
    if ((n === expected) !== this.negated) return;
    panic(
      `expect(received).${this.negated ? "not." : ""}toHaveBeenCalledTimes(expected)\n\nExpected number of calls: ${this.negated ? "not " : ""}${expected}\nReceived number of calls: ${n}`,
    );
  }

  __calledWith(
    check: (
      x: Ref<Expectation<T>>,
      value: Ref<T>,
    ) => { matched: boolean; expected: string; calls: string },
  ): void {
    const r = check(this, this.value);
    if (r.matched !== this.negated) return;
    panic(
      `expect(received).${this.negated ? "not." : ""}toHaveBeenCalledWith(expected)\n\nExpected: ${this.negated ? "not " : ""}${r.expected}\nReceived calls: ${r.calls}`,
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

// Snapshot of a mock function's recorded calls and results.
export type MockInfo<Args, R> = {
  calls: Args[];
  results: R[];
};

type MockState<Args extends unknown[], R> = {
  calls: Args[];
  results: R[];
  impl: ((...args: Args) => R) | undefined;
  returnValues: R[];
};

// A typed test function that records each call's arguments and result under a Lock so clones and
// closures derived from it stay safe across tasks.
export class MockFn<Args extends unknown[], R> {
  #state: shared<{ lock: Lock<MockState<Args, R>> }>;

  constructor(impl?: (...args: Args) => R) {
    this.#state = shared({
      lock: new Lock<MockState<Args, R>>({
        calls: [],
        results: [],
        impl,
        returnValues: [],
      }),
    });
  }

  // Calls the mock, recording its arguments and result atomically once the implementation returns.
  call(this: Ref<this>, ...args: Args): R {
    const captured = args.clone();
    const impl: ((...args: Args) => R) | undefined = this.#state.lock.update(
      (s) => (s.impl !== undefined ? s.impl!.clone() : undefined),
    );
    const res: R =
      impl !== undefined ? impl(...args) : this.#fallbackReturn();
    const recorded = res.clone();
    this.#state.lock.update((s) => {
      s.calls.push(captured);
      s.results.push(recorded);
    });
    return res;
  }

  #fallbackReturn(this: Ref<this>): R {
    const ret: R[] = this.#state.lock.update((s) => s.returnValues.clone());
    if (ret.length > 0) return ret[0]!.clone();
    return panic(
      "mock function called with no implementation or return value",
    );
  }

  // Recorded calls and results as a snapshot safe to read while other tasks may still call the mock.
  get mock(): MockInfo<Args, R> {
    return this.#state.lock.update((s): MockInfo<Args, R> => ({
      calls: s.calls.clone(),
      results: s.results.clone(),
    }));
  }

  // Clears recorded calls and results while keeping the configured implementation or return value.
  mockClear(this: Ref<this>): void {
    this.#state.lock.update((s) => {
      s.calls = [];
      s.results = [];
    });
  }

  // Clears recorded calls, results, implementation, and configured return value.
  mockReset(this: Ref<this>): void {
    this.#state.lock.update((s) => {
      s.calls = [];
      s.results = [];
      s.impl = undefined;
      s.returnValues = [];
    });
  }

  // Configures a constant value returned by subsequent calls.
  mockReturnValue(this: Ref<this>, value: R): void {
    this.#state.lock.update((s) => {
      s.impl = undefined;
      s.returnValues = [value];
    });
  }

  // Replaces the implementation invoked by subsequent calls.
  mockImplementation(
    this: Ref<this>,
    impl: ((...args: Args) => R) | undefined,
  ): void {
    this.#state.lock.update((s) => {
      s.impl = impl;
      s.returnValues = [];
    });
  }

  // Returns a handle sharing the same locked call log, safe to send into spawned tasks.
  clone(this: Ref<this>): MockFn<Args, R> {
    let copy = new MockFn<Args, R>();
    copy.#state = this.#state.clone();
    return copy;
  }

  // Internal helper used when coercing a MockFn into a stored callable without moving the mock.
  __bind<F>(this: Ref<this>, make: (m: MockFn<Args, R>) => F): F {
    return make(this.clone());
  }

  __callCount(this: Ref<this>): usize {
    return this.#state.lock.update((s) => s.calls.length);
  }

  __calls(this: Ref<this>): Args[] {
    return this.#state.lock.update((s) => s.calls.clone());
  }

  __packArgs(this: Ref<this>, ...args: Args): Args {
    return args;
  }

  __matchCall(
    this: Ref<this>,
    expected: Args,
    eq: (a: Ref<Args>, b: Ref<Args>) => boolean,
    showArg: (v: Ref<Args>) => string,
    showCalls: (v: Ref<Args[]>) => string,
  ): { matched: boolean; expected: string; calls: string } {
    const box: Args[] = [expected];
    const matched = this.#state.lock.update((s) => {
      for (const e of box) {
        for (const c of s.calls) {
          if (eq(c, e)) return true;
        }
      }
      return false;
    });
    let expectedShown = "";
    for (const e of box) expectedShown = showArg(e);
    return {
      matched,
      expected: expectedShown,
      calls: showCalls(this.__calls()),
    };
  }
}

export function fn<Args extends unknown[] = [], R = void>(
  impl?: (...args: Args) => R,
): MockFn<Args, R> {
  return new MockFn<Args, R>(impl);
}

function lines(mark: string, text: string): string {
  return text
    .split("\n")
    .map((line) => `${mark} ${line}\n`)
    .join("");
}
