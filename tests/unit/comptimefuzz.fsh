// The comptime-against-native fuzzer's programs and its reading of how each side ended.
import {
  comptimeFailure,
  difference,
  nativeEnding,
  program,
} from "../../scripts/fuzzprograms.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got ${got}, want ${want}`);
}

test("a seed gives the same program every time, differing only in its main", () => {
  const a = program(42, false);
  same(program(42, false), a);
  assert(a !== program(43, false), "two seeds gave the same program");
  same(
    program(42, true),
    a.replace("console.log(run())", "console.log(comptime run())"),
  );
  assert(
    a.startsWith("// seed: 42\n") && a.includes("function run(): string {"),
    a,
  );
});

test("a native run's panic is the line after where it panicked", () => {
  const e = nativeEnding(
    101,
    "",
    "panicked at /tmp/x/native.fsh:3:10:\nattempt to divide by zero\n",
  );
  same(`${e.kind} ${e.text}`, "panic attempt to divide by zero");
  const ok = nativeEnding(0, "1 true\n2\n", "");
  same(`${ok.kind} ${ok.text}`, "ok 1 true\n2\n");
  same(nativeEnding(139, "", "").kind, "broken");
});

test("a comptime build's error gives its panic, its limit, or what refused it", () => {
  const p = comptimeFailure(
    "main.fsh:4:30: error[E0801]: this comptime code panicked: attempt to add with overflow\n 4 | ...\n",
  );
  same(`${p.kind} ${p.text}`, "panic attempt to add with overflow");
  same(
    comptimeFailure(
      "main.fsh:1:1: error: this comptime code took more than 10,000,000 steps\n",
    ).kind,
    "limit",
  );
  same(
    comptimeFailure(
      "main.fsh:1:1: error[E0101]: an array's index is a 'usize', not 'i64'\n",
    ).kind,
    "broken",
  );
});

test("two endings agree only in kind and text", () => {
  const a = nativeEnding(
    101,
    "",
    "panicked at a.fsh:1:1:\nindex out of bounds: the len is 2 but the index is 5\n",
  );
  const b = comptimeFailure(
    "a.fsh:1:1: error: this comptime code panicked: index out of bounds: the len is 2 but the index is 2\n",
  );
  same(difference(a, a), "");
  same(
    difference(a, b),
    "native panic: index out of bounds: the len is 2 but the index is 5\ncomptime panic: index out of bounds: the len is 2 but the index is 2",
  );
});
