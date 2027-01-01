import { diffHunks } from "std:diff";
import { env } from "std:process";
import { inspect } from "std:util";

// How many snapshots this process has matched. Each test runs in a process of its own, so a test's
// snapshots are numbered from 1, as Jest numbers them.
const matched = new Atomic(0);
// Separate counter for inline snapshots so they never shift external snapshot numbering.
const inlineMatched = new Atomic(0);

// Limits on formatted failure diffs so very large values stay fast and bounded in memory and output.
const DIFF_CONTEXT: i64 = 3;
const MAX_DIFF_BYTES: usize = 32768;
const MAX_DIFF_LINES: usize = 200;
const MAX_SINGLE_LINE: usize = 4096;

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
  toMatchObject<E>(_expected: E): void {}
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
  toMatchInlineSnapshot(_expected?: string): void {}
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

  // A value formatted across lines for line-by-line diffs.
  __shownDiff<V>(value: Ref<V>): string {
    return inspect(value, { compact: false, depth: 6 });
  }

  // A string shown as actual lines when multi-line, or quoted via inspect when single-line.
  __shownString(value: Ref<string>): string {
    return value.includes("\n") ? `${value}` : inspect(value);
  }

  // Formats a projected object subset as lines for `toMatchObject` diffs.
  __formatSubset(entries: [string, string][]): string {
    if (entries.length === 0) return "{}";
    let out: string[] = ["{"];
    for (let i: usize = 0; i < entries.length; i++) {
      const k = entries[i]![0];
      const v = entries[i]![1];
      const comma = i + 1 < entries.length ? "," : "";
      const vLines = v.split("\n");
      if (vLines.length === 1) {
        out.push(`  ${k}: ${v}${comma}`);
      } else {
        out.push(`  ${k}: ${vLines[0]!}`);
        for (let j: usize = 1; j < vLines.length; j++) {
          const end = j + 1 === vLines.length ? comma : "";
          out.push(`  ${vLines[j]!}${end}`);
        }
      }
    }
    out.push("}");
    return out.join("\n");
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

  // An equality comparison (`toBe`, `toEqual`, `toStrictEqual`) that prints a unified diff on failure.
  __comparedDiff(
    expected: T,
    pass: (value: Ref<T>, expected: Ref<T>) => boolean,
    show: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
    call: string,
  ): void {
    if (pass(this.value, expected) !== this.negated) return;
    const exp = show(this, expected);
    const rec = show(this, this.value);
    if (this.negated) {
      this.#failed(call, exp, rec);
      return;
    }
    this.#failedDiff(call, exp, rec);
  }

  // An equality comparison on strings: multi-line strings are diffed as actual lines rather than
  // with `\n` escapes; single-line strings are shown quoted.
  __comparedText(
    expected: T,
    pass: (value: Ref<T>, expected: Ref<T>) => boolean,
    asText: (value: Ref<T>) => string,
    call: string,
  ): void {
    if (pass(this.value, expected) !== this.negated) return;
    const expRaw = asText(expected);
    const recRaw = asText(this.value);
    if (this.negated) {
      this.#failed(call, inspect(expRaw), inspect(recRaw));
      return;
    }
    if (expRaw.includes("\n") || recRaw.includes("\n")) {
      this.#failedDiff(call, expRaw, recRaw);
      return;
    }
    this.#failedDiff(call, inspect(expRaw), inspect(recRaw));
  }

  // A subset object comparison (`toMatchObject`) that diffs only the expected fields.
  __matchObject<E>(
    expected: E,
    pass: (value: Ref<T>, expected: Ref<E>) => boolean,
    showExpected: (x: Ref<Expectation<T>>, value: Ref<E>) => string,
    showReceived: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
  ): void {
    if (pass(this.value, expected) !== this.negated) return;
    const exp = showExpected(this, expected);
    const rec = showReceived(this, this.value);
    if (this.negated) {
      this.#failed("toMatchObject(expected)", exp, rec);
      return;
    }
    this.#failedDiff("toMatchObject(expected)", exp, rec);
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
    if (n > 0 !== this.negated) return;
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

  #failedDiff(call: string, expected: string, received: string): void {
    const body = formatDiff(expected, received, true);
    panic(`expect(received).${call}\n\n${body}`);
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
    const diff = formatDiff(expected, received, false);
    panic(
      `snapshot ${n} doesn't match the one stored; run 'fishc test --update' to store the new one\n${diff}`,
    );
  }

  // toMatchInlineSnapshot's check: when called with no argument on the first run, or when
  // FISH_SNAPSHOT_UPDATE is set and the value differs, records an inline edit for 'fishc test' to
  // write back into the test file; otherwise compares against the expected string after stripping
  // added template indentation.
  __inlineSnapshot(
    expected: string | undefined,
    file: string,
    argsStart: usize,
    argsEnd: usize,
    fileHash: string,
    show: (x: Ref<Expectation<T>>, value: Ref<T>) => string,
  ): void {
    const dir = env("FISH_SNAPSHOT_DIR") ?? "";
    const updating = env("FISH_SNAPSHOT_UPDATE") === "1";
    const received = show(this, this.value);
    if (expected === undefined) {
      if (dir === "")
        panic(
          "toMatchInlineSnapshot() with no expected value needs 'fishc test' to write the snapshot into the test file",
        );
      if (file === "")
        panic(
          "toMatchInlineSnapshot() couldn't determine the source file to write the snapshot into",
        );
      const n = inlineMatched.add(1) + 1;
      const edit: __InlineSnapshotEdit = {
        file,
        start: argsStart,
        end: argsEnd,
        hash: fileHash,
        received,
        update: false,
      };
      try {
        fileWriteSync(
          `${dir}/${n}.inline`,
          new TextEncoder().encode(JSON.stringify(edit)),
        );
      } catch (e) {
        panic(`inline snapshot ${n} couldn't be written: ${e.message}`);
      }
      return;
    }
    const normalized = __dedentInlineSnapshot(expected!);
    if (normalized === received) return;
    if (updating) {
      if (dir === "")
        panic(
          "toMatchInlineSnapshot() update needs 'fishc test --update' to rewrite the test file",
        );
      if (file === "")
        panic(
          "toMatchInlineSnapshot() couldn't determine the source file to update the snapshot in",
        );
      const n = inlineMatched.add(1) + 1;
      const edit: __InlineSnapshotEdit = {
        file,
        start: argsStart,
        end: argsEnd,
        hash: fileHash,
        received,
        update: true,
      };
      try {
        fileWriteSync(
          `${dir}/${n}.inline`,
          new TextEncoder().encode(JSON.stringify(edit)),
        );
      } catch (e) {
        panic(`inline snapshot ${n} couldn't be written: ${e.message}`);
      }
      return;
    }
    const diff = formatDiff(normalized, received, false);
    panic(
      `inline snapshot doesn't match; run 'fishc test --update' to update it\n${diff}`,
    );
  }
}

type __InlineSnapshotEdit = {
  file: string;
  start: usize;
  end: usize;
  hash: string;
  received: string;
  update: boolean;
};

// Strips the leading and trailing newline and common leading indentation from a multi-line
// template literal inline snapshot, matching Jest's and Vitest's formatting.
function __dedentInlineSnapshot(expected: string): string {
  if (!expected.startsWith("\n")) return expected;
  const raw = expected.split("\n");
  if (raw.length < 2) return expected;
  let lines = raw.slice(1);
  if (lines.length > 0 && /^[ \t]*$/.test(lines[lines.length - 1]!)) {
    lines = lines.slice(0, -1);
  }
  let minIndent: usize = 0;
  let hasContent = false;
  for (const line of lines) {
    if (/^[ \t]*$/.test(line)) continue;
    let indent: usize = 0;
    while (
      indent < line.length &&
      (line.charAt(indent as i64) === " " ||
        line.charAt(indent as i64) === "\t")
    ) {
      indent++;
    }
    if (!hasContent || indent < minIndent) {
      minIndent = indent;
      hasContent = true;
    }
  }
  if (!hasContent || minIndent === 0) return lines.join("\n");
  let out: string[] = [];
  for (const line of lines) {
    if (/^[ \t]*$/.test(line)) out.push("");
    else out.push(line.slice(minIndent as i64));
  }
  return out.join("\n");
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
    const res: R = impl !== undefined ? impl(...args) : this.#fallbackReturn();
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
    return panic("mock function called with no implementation or return value");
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

// Codegen writes the JSON Schema of T in place of this call.
function __fakeSchema<T>(): string {
  return "{}";
}

// Generates deterministic fake test data of any JSON-representable type `T` from an optional seed
// and optional shallow field overrides (`Partial<T>`).
export function fake<T>(seed?: i64, _overridesJson?: string): T {
  const schema = __fakeSchema<T>();
  const base = __fakeJson(schema, seed ?? 0);
  const text =
    _overridesJson !== undefined && _overridesJson !== ""
      ? __fakeMerge(base, _overridesJson)
      : base;
  try {
    return JSON.parse<T>(text);
  } catch (e) {
    return panic(`fake<T> could not build value: ${e.message}`);
  }
}

// Deterministic 31-bit linear congruential generator matching `fishc mock`.
type __FakeRng = { state: i64 };

function __fakeNext(r: Mut<__FakeRng>): i64 {
  r.state = (r.state * 1103515245 + 12345) % 2147483648;
  return r.state >> 8;
}

function __fakeRng(seed: i64): __FakeRng {
  let s = seed % 2147483648;
  if (s < 0) s = s + 2147483648;
  let r: __FakeRng = { state: s };
  __fakeNext(r);
  __fakeNext(r);
  return r;
}

function __fakePick(r: Mut<__FakeRng>, n: usize): usize {
  return (__fakeNext(r) % (n as i64)) as usize;
}

function __fakePickStr(r: Mut<__FakeRng>, items: Ref<string[]>): string {
  return items[__fakePick(r, items.length)]!.clone();
}

function __fakeMember(v: Ref<Json>, key: string): Ref<Json> | undefined {
  if (!(v instanceof Map)) return undefined;
  for (const [k, x] of v) if (k === key) return x;
  return undefined;
}

function __fakeTextOf(v: Ref<Json> | undefined): string | undefined {
  if (v !== undefined && typeof v === "string") return String(v);
  return undefined;
}

function __fakeNumberOf(v: Ref<Json> | undefined): f64 | undefined {
  if (v !== undefined && typeof v === "number") return v;
  return undefined;
}

function __fakeDef(doc: Ref<Json>, ref: string): Ref<Json> | undefined {
  const defsPrefix = "#/$defs/";
  if (ref.startsWith(defsPrefix)) {
    const defs = __fakeMember(doc, "$defs");
    if (defs === undefined) return undefined;
    return __fakeMember(defs, ref.slice(defsPrefix.length as i64));
  }
  const compPrefix = "#/components/schemas/";
  if (ref.startsWith(compPrefix)) {
    const all = __fakeMember(doc, "components");
    if (all === undefined) return undefined;
    const schemas = __fakeMember(all, "schemas");
    if (schemas === undefined) return undefined;
    return __fakeMember(schemas, ref.slice(compPrefix.length as i64));
  }
  return undefined;
}

function __fakeTypesOf(schema: Ref<Json>): string[] {
  const named = __fakeMember(schema, "type");
  let out: string[] = [];
  if (named !== undefined && typeof named === "string") out.push(String(named));
  else if (named !== undefined && Array.isArray(named)) {
    for (const t of named) if (typeof t === "string") out.push(String(t));
  } else if (
    __fakeMember(schema, "properties") !== undefined ||
    __fakeMember(schema, "additionalProperties") !== undefined
  )
    out.push("object");
  else if (
    __fakeMember(schema, "items") !== undefined ||
    __fakeMember(schema, "prefixItems") !== undefined
  )
    out.push("array");
  return out;
}

function __fakeTwo(n: i64): string {
  return n < 10 ? "0" + String(n) : String(n);
}

function __fakePadNum(n: i64, width: i64): string {
  let s = String(n);
  while ((s.length as i64) < width) s = "0" + s;
  return s;
}

function __fakeUuid(r: Mut<__FakeRng>): string {
  const digits = "0123456789abcdef";
  let s = "";
  for (let i: i64 = 0; i < 32; i++) {
    if (i === 8 || i === 12 || i === 16 || i === 20) s += "-";
    if (i === 12) s += "4";
    else if (i === 16) s += digits.charAt(8 + (__fakeNext(r) % 4));
    else s += digits.charAt(__fakeNext(r) % 16);
  }
  return s;
}

const __FAKE_FIRST_NAMES: string[] = [
  "Ada",
  "Grace",
  "Alan",
  "Linus",
  "Ken",
  "Margaret",
  "Barbara",
  "Donald",
  "Leslie",
  "Edsger",
  "Nadia",
  "Kofi",
];

const __FAKE_LAST_NAMES: string[] = [
  "Lovelace",
  "Hopper",
  "Turing",
  "Torvalds",
  "Thompson",
  "Hamilton",
  "Liskov",
  "Knuth",
  "Lamport",
  "Dijkstra",
  "Okafor",
  "Mensah",
];

const __FAKE_WORDS: string[] = [
  "amber",
  "cedar",
  "coral",
  "delta",
  "ember",
  "fjord",
  "grove",
  "harbor",
  "ivory",
  "maple",
  "orbit",
  "quartz",
];

const __FAKE_COUNTRIES: string[] = [
  "United States",
  "United Kingdom",
  "Canada",
  "Germany",
  "Japan",
  "Nigeria",
  "Brazil",
  "France",
  "Australia",
  "India",
];

const __FAKE_COUNTRY_CODES: string[] = [
  "US",
  "GB",
  "CA",
  "DE",
  "JP",
  "NG",
  "BR",
  "FR",
  "AU",
  "IN",
];

const __FAKE_CITIES: string[] = [
  "San Francisco",
  "London",
  "Tokyo",
  "Lagos",
  "Berlin",
  "Toronto",
  "Paris",
  "Sydney",
  "Austin",
  "Seoul",
];

const __FAKE_CURRENCIES: string[] = [
  "USD",
  "EUR",
  "GBP",
  "JPY",
  "CAD",
  "AUD",
  "NGN",
];

function __fakeString(
  schema: Ref<Json>,
  r: Mut<__FakeRng>,
  fieldName: string,
): string {
  const format = __fakeTextOf(__fakeMember(schema, "format")) ?? "";
  const lower = fieldName.toLowerCase();
  const norm = lower.replaceAll("_", "").replaceAll("-", "");
  const n = __fakeNext(r) % 10000;
  let s = "string-" + String(n);
  let isEmail = false;

  if (
    format === "date-time" ||
    norm === "createdat" ||
    norm === "updatedat" ||
    norm === "deletedat" ||
    norm === "timestamp" ||
    norm === "datetime" ||
    fieldName.endsWith("At") ||
    lower.endsWith("_at")
  ) {
    const mon = 1 + (__fakeNext(r) % 12);
    const day = 1 + (__fakeNext(r) % 28);
    const hour = __fakeNext(r) % 24;
    const min = __fakeNext(r) % 60;
    const sec = __fakeNext(r) % 60;
    s =
      "2026-" +
      __fakeTwo(mon) +
      "-" +
      __fakeTwo(day) +
      "T" +
      __fakeTwo(hour) +
      ":" +
      __fakeTwo(min) +
      ":" +
      __fakeTwo(sec) +
      "Z";
  } else if (
    format === "date" ||
    norm === "date" ||
    norm === "birthdate" ||
    norm === "birthday" ||
    norm === "dob" ||
    norm.endsWith("date")
  ) {
    const mon = 1 + (__fakeNext(r) % 12);
    const day = 1 + (__fakeNext(r) % 28);
    s = "2026-" + __fakeTwo(mon) + "-" + __fakeTwo(day);
  } else if (
    format === "email" ||
    norm === "email" ||
    norm === "emailaddress" ||
    norm.endsWith("email")
  ) {
    const first = __fakePickStr(r, __FAKE_FIRST_NAMES).toLowerCase();
    s = first + String(n % 1000) + "@example.com";
    isEmail = true;
  } else if (
    format === "uri" ||
    format === "url" ||
    norm === "url" ||
    norm.endsWith("url") ||
    norm === "website" ||
    norm === "homepage" ||
    norm === "link" ||
    norm === "href" ||
    norm === "avatar" ||
    norm === "image"
  ) {
    const prefix =
      norm.includes("avatar") || norm.includes("image")
        ? "https://example.com/avatars/"
        : "https://example.com/items/";
    const suffix =
      norm.includes("avatar") || norm.includes("image") ? ".png" : "";
    s = prefix + String(n) + suffix;
  } else if (format === "uuid" || norm === "uuid" || norm === "guid") {
    s = __fakeUuid(r);
  } else if (
    norm === "id" ||
    fieldName.endsWith("Id") ||
    lower.endsWith("_id")
  ) {
    s = "id-" + String(1 + (n % 9999));
  } else if (norm === "firstname" || norm === "givenname") {
    s = __fakePickStr(r, __FAKE_FIRST_NAMES);
  } else if (
    norm === "lastname" ||
    norm === "surname" ||
    norm === "familyname"
  ) {
    s = __fakePickStr(r, __FAKE_LAST_NAMES);
  } else if (
    norm === "name" ||
    norm === "fullname" ||
    norm === "displayname" ||
    norm === "author"
  ) {
    s =
      __fakePickStr(r, __FAKE_FIRST_NAMES) +
      " " +
      __fakePickStr(r, __FAKE_LAST_NAMES);
  } else if (norm === "username" || norm === "handle" || norm === "login") {
    s = __fakePickStr(r, __FAKE_FIRST_NAMES).toLowerCase() + String(n % 1000);
  } else if (
    norm === "phone" ||
    norm === "phonenumber" ||
    norm === "mobile" ||
    norm === "tel"
  ) {
    s =
      "+1-555-" +
      __fakePadNum(__fakeNext(r) % 1000, 3) +
      "-" +
      __fakePadNum(__fakeNext(r) % 10000, 4);
  } else if (norm === "slug") {
    s =
      __fakePickStr(r, __FAKE_WORDS) +
      "-" +
      __fakePickStr(r, __FAKE_WORDS) +
      "-" +
      String(n % 1000);
  } else if (norm === "country") {
    s = __fakePickStr(r, __FAKE_COUNTRIES);
  } else if (norm === "countrycode") {
    s = __fakePickStr(r, __FAKE_COUNTRY_CODES);
  } else if (norm === "city") {
    s = __fakePickStr(r, __FAKE_CITIES);
  } else if (norm === "currency") {
    s = __fakePickStr(r, __FAKE_CURRENCIES);
  } else if (norm === "title" || norm === "subject") {
    s = "Sample " + __fakePickStr(r, __FAKE_WORDS) + " " + String(n % 1000);
  } else if (
    norm === "description" ||
    norm === "bio" ||
    norm === "summary" ||
    norm === "body" ||
    norm === "message"
  ) {
    s =
      "Generated " +
      __fakePickStr(r, __FAKE_WORDS) +
      " " +
      __fakePickStr(r, __FAKE_WORDS) +
      " " +
      String(n % 1000);
  }

  const least = __fakeNumberOf(__fakeMember(schema, "minLength"));
  const most = __fakeNumberOf(__fakeMember(schema, "maxLength"));
  if (most !== undefined && (s.length as f64) > most!) {
    const cap = most! as i64;
    if (isEmail && cap >= 5) {
      const domain = "@e.co";
      const localCap = cap - 5;
      let local = "u" + String(n);
      if ((local.length as i64) > localCap) local = local.slice(0, localCap);
      s = local + domain;
    } else {
      s = cap <= 0 ? "" : s.slice(0, cap);
    }
  }
  while (least !== undefined && (s.length as f64) < least!) s += "x";
  if (most !== undefined && (s.length as f64) > most!) {
    const cap = most! as i64;
    s = cap <= 0 ? "" : s.slice(0, cap);
  }
  return JSON.stringify(s);
}

function __fakeNumber(
  schema: Ref<Json>,
  r: Mut<__FakeRng>,
  integer: boolean,
  fieldName: string,
): string {
  const schemaMin = __fakeNumberOf(__fakeMember(schema, "minimum"));
  const schemaMax = __fakeNumberOf(__fakeMember(schema, "maximum"));
  const lower = fieldName.toLowerCase();
  const norm = lower.replaceAll("_", "").replaceAll("-", "");

  let hintLow: f64 = 0.0;
  let hintHigh: f64 = 1000.0;
  if (norm === "age") {
    hintLow = 18.0;
    hintHigh = 85.0;
  } else if (norm === "port") {
    hintLow = 1024.0;
    hintHigh = 65535.0;
  } else if (norm === "year") {
    hintLow = 2000.0;
    hintHigh = 2026.0;
  } else if (norm === "month") {
    hintLow = 1.0;
    hintHigh = 12.0;
  } else if (norm === "day") {
    hintLow = 1.0;
    hintHigh = 28.0;
  } else if (
    norm === "price" ||
    norm === "amount" ||
    norm === "cost" ||
    norm === "total" ||
    norm === "balance" ||
    norm === "salary"
  ) {
    hintLow = 1.0;
    hintHigh = 10000.0;
  } else if (norm === "rating") {
    hintLow = 1.0;
    hintHigh = 5.0;
  } else if (norm === "score" || norm === "percent" || norm === "percentage") {
    hintLow = 0.0;
    hintHigh = 100.0;
  } else if (
    norm === "id" ||
    fieldName.endsWith("Id") ||
    lower.endsWith("_id")
  ) {
    hintLow = 1.0;
    hintHigh = 10000.0;
  } else if (
    norm === "count" ||
    norm === "quantity" ||
    norm === "limit" ||
    norm === "size"
  ) {
    hintLow = 1.0;
    hintHigh = 100.0;
  } else if (norm === "latitude" || norm === "lat") {
    hintLow = -90.0;
    hintHigh = 90.0;
  } else if (norm === "longitude" || norm === "lng" || norm === "lon") {
    hintLow = -180.0;
    hintHigh = 180.0;
  }

  let low =
    schemaMin !== undefined
      ? schemaMin! > hintLow
        ? schemaMin!
        : hintLow
      : hintLow;
  let high =
    schemaMax !== undefined
      ? schemaMax! < hintHigh
        ? schemaMax!
        : hintHigh
      : hintHigh;
  if (low > high) {
    if (schemaMin !== undefined && schemaMax !== undefined) {
      low = schemaMin!;
      high = schemaMax!;
    } else if (schemaMin !== undefined) {
      low = schemaMin!;
      high = schemaMin! + 1000.0;
    } else {
      high = schemaMax!;
      low = schemaMax! - 1000.0;
    }
  }

  const rawSpan = high - low;
  const cappedSpan = rawSpan > 1000000.0 ? 1000000.0 : rawSpan;
  const span = Math.floor(cappedSpan) as i64;
  const loInt = Math.ceil(low) as i64;
  const hiInt = Math.floor(high) as i64;
  const whole = loInt + (span > 0 ? __fakeNext(r) % (span + 1) : 0);
  const clampedInt = whole > hiInt ? hiInt : whole < loInt ? loInt : whole;
  if (integer || span <= 0) return String(clampedInt);
  const frac = ((__fakeNext(r) % 100) as f64) / 100.0;
  const val = (clampedInt as f64) + frac;
  if (val > high) return String(high);
  if (val < low) return String(low);
  return String(val);
}

function __fakeIsTerminal(schema: Ref<Json>): boolean {
  if (!(schema instanceof Map)) return true;
  if (__fakeMember(schema, "$ref") !== undefined) return false;
  if (__fakeMember(schema, "const") !== undefined) return true;
  if (__fakeMember(schema, "enum") !== undefined) return true;
  const types = __fakeTypesOf(schema);
  for (const t of types) {
    if (
      t === "null" ||
      t === "boolean" ||
      t === "integer" ||
      t === "number" ||
      t === "string"
    )
      return true;
  }
  return false;
}

function __fakeSingular(fieldName: string): string {
  if (fieldName.length > 3 && fieldName.endsWith("s"))
    return fieldName.slice(0, (fieldName.length as i64) - 1);
  return "";
}

function __fakeMade(
  doc: Ref<Json>,
  schema: Ref<Json>,
  r: Mut<__FakeRng>,
  depth: i64,
  fieldName: string,
): string {
  if (depth > 12 || !(schema instanceof Map)) return "null";
  const ref = __fakeTextOf(__fakeMember(schema, "$ref"));
  if (ref !== undefined) {
    const target = __fakeDef(doc, ref!);
    return target === undefined
      ? "null"
      : __fakeMade(doc, target, r, depth + 1, fieldName);
  }
  const constant = __fakeMember(schema, "const");
  if (constant !== undefined) return JSON.stringify(constant);
  const values = __fakeMember(schema, "enum");
  if (values !== undefined && Array.isArray(values) && values.length > 0)
    return JSON.stringify(values[__fakePick(r, values.length)]!);
  for (const key of ["anyOf", "oneOf", "allOf"]) {
    const options = __fakeMember(schema, key);
    if (options !== undefined && Array.isArray(options) && options.length > 0) {
      if (key === "allOf")
        return __fakeMade(doc, options[0]!, r, depth + 1, fieldName);
      if (depth >= 3) {
        // Prefer null or a primitive/const option so recursive unions terminate cleanly.
        for (const o of options) {
          if (o instanceof Map && __fakeTypesOf(o).includes("null"))
            return "null";
        }
        for (const o of options) {
          if (__fakeIsTerminal(o))
            return __fakeMade(doc, o, r, depth + 1, fieldName);
        }
      }
      return __fakeMade(
        doc,
        options[__fakePick(r, options.length)]!,
        r,
        depth + 1,
        fieldName,
      );
    }
  }
  const types = __fakeTypesOf(schema);
  let kind = types.length === 0 ? "null" : types[0]!;
  for (const t of types) if (kind === "null" && t !== "null") kind = t;
  if (kind === "boolean") return __fakeNext(r) % 2 === 0 ? "true" : "false";
  if (kind === "integer" || kind === "number")
    return __fakeNumber(schema, r, kind === "integer", fieldName);
  if (kind === "string") return __fakeString(schema, r, fieldName);
  if (kind === "array") {
    let items: string[] = [];
    const least = __fakeNumberOf(__fakeMember(schema, "minItems")) ?? 0.0;
    const most = __fakeNumberOf(__fakeMember(schema, "maxItems"));
    const elemField = __fakeSingular(fieldName);
    const prefix = __fakeMember(schema, "prefixItems");
    if (prefix !== undefined && Array.isArray(prefix)) {
      for (let i: usize = 0; i < prefix.length; i++) {
        if ((i as f64) < least) {
          items.push(__fakeMade(doc, prefix[i]!, r, depth + 1, ""));
        } else if (depth < 3 && __fakeNext(r) % 2 === 0) {
          items.push(__fakeMade(doc, prefix[i]!, r, depth + 1, ""));
        } else {
          break;
        }
      }
    }
    const rest = __fakeMember(schema, "items");
    if (rest !== undefined && rest instanceof Map) {
      const cap = most !== undefined ? most! : least + 3.0;
      let target: f64 = least;
      if (depth < 3) {
        const minCount = least > 0.0 ? least : cap >= 1.0 ? 1.0 : 0.0;
        const maxCount = cap < minCount ? minCount : cap;
        const span = Math.floor(maxCount - minCount) as i64;
        const capped = span > 3 ? 3 : span;
        target =
          minCount +
          (capped > 0 ? ((__fakeNext(r) % (capped + 1)) as f64) : 0.0);
      }
      while ((items.length as f64) < target)
        items.push(__fakeMade(doc, rest, r, depth + 1, elemField));
    }
    return "[" + items.join(",") + "]";
  }
  if (kind === "object") {
    let fields: string[] = [];
    let required = new Set<string>();
    const reqList = __fakeMember(schema, "required");
    if (reqList !== undefined && Array.isArray(reqList)) {
      for (const req of reqList) {
        if (typeof req === "string") required.add(String(req));
      }
    }
    const properties = __fakeMember(schema, "properties");
    if (properties !== undefined && properties instanceof Map) {
      for (const [k, p] of properties) {
        if (required.has(k) || (depth < 3 && __fakeNext(r) % 2 === 0)) {
          fields.push(
            JSON.stringify(k) + ":" + __fakeMade(doc, p, r, depth + 1, k),
          );
        }
      }
    }
    const extra = __fakeMember(schema, "additionalProperties");
    if (fields.length === 0 && extra !== undefined && extra instanceof Map) {
      if (depth < 3) {
        const count: i64 = 1 + (__fakeNext(r) % 2);
        for (let i: i64 = 1; i <= count; i++) {
          const key = "key" + String(i);
          fields.push(
            JSON.stringify(key) +
              ":" +
              __fakeMade(doc, extra, r, depth + 1, ""),
          );
        }
      }
    }
    return "{" + fields.join(",") + "}";
  }
  return "null";
}

function __fakeJson(schemaText: string, seed: i64): string {
  try {
    const doc = JSON.parse(schemaText);
    let r = __fakeRng(seed);
    return __fakeMade(doc, doc, r, 0, "");
  } catch (e) {
    return panic(`fake<T> internal schema error: ${e.message}`);
  }
}

function __fakeMerge(baseJson: string, overridesJson: string): string {
  try {
    const base = JSON.parse(baseJson);
    const over = JSON.parse(overridesJson);
    if (base instanceof Map && over instanceof Map) {
      let merged = new Map<string, Json>();
      for (const [k, v] of base) merged.set(k.clone(), v.clone());
      for (const [k, v] of over) merged.set(k.clone(), v.clone());
      return JSON.stringify(merged);
    }
    if (Array.isArray(base) && Array.isArray(over)) {
      let merged: Json[] = [];
      for (const v of base) merged.push(v.clone());
      for (let i: usize = 0; i < over.length; i++) {
        const v: Ref<Json> = over[i]!;
        if (v !== null) {
          if (i < merged.length) merged[i] = v.clone();
          else merged.push(v.clone());
        }
      }
      return JSON.stringify(merged);
    }
    return overridesJson;
  } catch (_e) {
    return baseJson;
  }
}

function lines(mark: string, text: string): string {
  return text
    .split("\n")
    .map((line) => `${mark} ${line}\n`)
    .join("");
}

function truncateSingleLine(text: string): string {
  if (text.length <= MAX_SINGLE_LINE) return text;
  return `${text.slice(0, MAX_SINGLE_LINE as i64)}... (truncated, ${text.length} bytes total)`;
}

function countLines(text: string): i64 {
  if (text.length === 0) return 0;
  let n: i64 = 0;
  let at: usize = 0;
  while (at < text.length) {
    const end = text.indexOf("\n", at as i64);
    at = end < 0 ? text.length : (end as usize) + 1;
    n++;
  }
  return n;
}

function firstDiffOffset(a: string, b: string): usize {
  const limit = a.length < b.length ? a.length : b.length;
  let i: usize = 0;
  while (i < limit && a.charCodeAt(i) === b.charCodeAt(i)) i++;
  return i;
}

function sliceBounded(
  text: string,
  start: usize,
  maxBytes: usize,
): { text: string; truncated: boolean } {
  const end = start + maxBytes < text.length ? start + maxBytes : text.length;
  const truncated = end < text.length;
  let out = text.slice(start as i64, end as i64);
  if (truncated) out = `${out}\n... (truncated, ${text.length} bytes total)`;
  return { text: out, truncated };
}

function boundInputs(
  expected: string,
  received: string,
): { expected: string; received: string; prefixNote: string } {
  if (expected.length <= MAX_DIFF_BYTES && received.length <= MAX_DIFF_BYTES)
    return { expected, received, prefixNote: "" };
  const diffAt = firstDiffOffset(expected, received);
  let start: usize = 0;
  let prefixNote = "";
  if (diffAt >= MAX_DIFF_BYTES / 2) {
    const back: usize = diffAt > 256 ? diffAt - 256 : 0;
    const nl = expected.indexOf("\n", back as i64);
    if (nl >= 0 && (nl as usize) < diffAt) start = (nl as usize) + 1;
    else start = back;
    prefixNote = `  ... (${start} bytes identical before first difference) ...`;
  }
  const expSlice = sliceBounded(expected, start, MAX_DIFF_BYTES);
  const recSlice = sliceBounded(received, start, MAX_DIFF_BYTES);
  return { expected: expSlice.text, received: recSlice.text, prefixNote };
}

function foldedLine(count: i64): string {
  return `  ... ${count} unchanged ${count === 1 ? "line" : "lines"} ...`;
}

// Formats a plain-text diff between `expected` and `received` with unchanged stretches folded
// and output size capped. When `withHeader` is true, prefixes `- Expected` / `+ Received`
// (or single-line `- Expected: ...` / `+ Received: ...` when neither value spans multiple lines).
function formatDiff(
  expected: string,
  received: string,
  withHeader: boolean,
): string {
  const multi = expected.includes("\n") || received.includes("\n");
  if (!multi) {
    const exp = truncateSingleLine(expected);
    const rec = truncateSingleLine(received);
    if (withHeader) return `- Expected: ${exp}\n+ Received: ${rec}`;
    return `- ${exp}\n+ ${rec}`;
  }
  const bounded = boundInputs(expected, received);
  const hunks = diffHunks(bounded.expected, bounded.received, DIFF_CONTEXT);
  if (hunks.length === 0) {
    const exp = truncateSingleLine(expected);
    const rec = truncateSingleLine(received);
    if (withHeader) return `- Expected: ${exp}\n+ Received: ${rec}`;
    return `- ${exp}\n+ ${rec}`;
  }
  const totalOld = countLines(bounded.expected);
  let out: string[] = [];
  if (withHeader) {
    out.push("- Expected");
    out.push("+ Received");
    out.push("");
  }
  if (bounded.prefixNote !== "") out.push(bounded.prefixNote);
  let prevOldEnd: i64 = 0;
  let emitted: usize = 0;
  let omitted: usize = 0;
  for (const h of hunks) {
    const skipped =
      h.oldCount === 0 ? h.oldStart - prevOldEnd : h.oldStart - 1 - prevOldEnd;
    if (skipped > 0) {
      if (emitted < MAX_DIFF_LINES) {
        out.push(foldedLine(skipped));
        emitted++;
      } else {
        omitted++;
      }
    }
    for (const l of h.lines) {
      if (emitted < MAX_DIFF_LINES) {
        const prefix =
          l.kind === "remove" ? "- " : l.kind === "add" ? "+ " : "  ";
        out.push(`${prefix}${l.line}`);
        emitted++;
      } else {
        omitted++;
      }
    }
    prevOldEnd = h.oldCount === 0 ? h.oldStart : h.oldStart + h.oldCount - 1;
  }
  const trailing = totalOld - prevOldEnd;
  if (trailing > 0) {
    if (emitted < MAX_DIFF_LINES) {
      out.push(foldedLine(trailing));
    } else {
      omitted++;
    }
  }
  if (omitted > 0)
    out.push(
      `  ... (${omitted} more diff ${omitted === 1 ? "line" : "lines"} omitted)`,
    );
  return out.join("\n");
}
