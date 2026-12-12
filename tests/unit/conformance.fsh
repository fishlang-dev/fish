// Reading tsc's conformance baselines and fishc's errors, and comparing the two, as
// scripts/conformance.fsh does. In process, importing only the logic.
import {
  fishCodes,
  fishLines,
  matched,
  tscLines,
  verdict,
} from "../../scripts/verdicts.fsh";

function same(got: i64[], want: i64[]): void {
  assert(
    got.join(",") === want.join(","),
    `got ${got.join(",")}, want ${want.join(",")}`,
  );
}

test("a baseline's header gives tsc's error lines, once each, in order", () => {
  const baseline = [
    "a.ts(9,3): error TS2322: Type 'string' is not assignable to type 'number'.\r",
    "  Type 'x' is not assignable.\r",
    "a.ts(4,1): error TS2454: Variable 'x' is used before being assigned.\r",
    "a.ts(9,10): error TS2322: Type 'string' is not assignable to type 'number'.\r",
    "lib.d.ts(1,1): error TS2300: Duplicate identifier.\r",
    "\r",
    "\r",
    "==== a.ts (3 errors) ====\r",
    "a.ts(20,1): error TS1005: not a header line.\r",
  ].join("\n");
  same(tscLines(baseline, "a.ts"), [4, 9]);
  same(tscLines("", "a.ts"), []);
});

test("a name that only starts like the case's is another file", () => {
  same(tscLines("ab.ts(2,1): error TS1005: ';' expected.\n", "a.ts"), []);
});

test("fishc's errors give their lines and codes, warnings and source lines left out", () => {
  const output = [
    "/tmp/x/a.ts:3:1: error[E0404]: only declarations are allowed at the top level; move this into main()",
    " 3 | f();",
    "   | ^^^",
    "",
    "/tmp/x/a.ts:7:5: warning[W0001]: unused variable 'y'",
    "/tmp/x/a.ts:1:2: error: something without a code",
    "/tmp/x/a.ts:3:9: error[E0101]: argument of type 'string' is not assignable",
    "error: could not compile due to 3 previous errors",
  ].join("\n");
  same(fishLines(output), [1, 3]);
  assert(
    fishCodes(output).join(",") === "E0404,E????,E0101",
    fishCodes(output).join(","),
  );
});

test("a case's verdict and the error lines both found", () => {
  assert(verdict([], []) === "both accept", "clean");
  assert(verdict([3], [3, 5]) === "both refuse", "refused");
  assert(verdict([], [1]) === "fish refuses valid", "over");
  assert(verdict([2], []) === "fish misses errors", "under");
  assert(matched([2, 4, 6], [1, 4, 6, 8]) === 2, "matched");
});
