// What scripts/interop.fsh reads from Autobahn's index.json and h2spec's output, and its table.
import {
  summary,
  table,
  tally,
  type Run,
} from "../../scripts/interopresults.fsh";

const INDEX = `{"fish-none": {
  "1.1.1": {"behavior": "OK", "behaviorClose": "OK", "duration": 2, "remoteCloseCode": 1000, "reportfile": "a.json"},
  "1.1.2": {"behavior": "NON-STRICT", "behaviorClose": "OK", "duration": 1, "remoteCloseCode": null, "reportfile": "b.json"},
  "6.4.1": {"behavior": "OK", "behaviorClose": "FAILED", "duration": 1, "remoteCloseCode": 1006, "reportfile": "c.json"},
  "5.1": {"behavior": "FAILED", "behaviorClose": "OK", "duration": 1, "remoteCloseCode": 1000, "reportfile": "d.json"},
  "7.13.1": {"behavior": "INFORMATIONAL", "behaviorClose": "INFORMATIONAL", "duration": 1, "remoteCloseCode": 1000, "reportfile": "e.json"},
  "12.1.1": {"behavior": "UNIMPLEMENTED", "behaviorClose": "UNIMPLEMENTED", "duration": 1, "remoteCloseCode": null, "reportfile": "f.json"}
}}`;

test("a case failing in its behavior or its close counts as failed, the rest by behavior", () => {
  try {
    const a = tally(INDEX, "fish-none");
    assert(
      a.cases === 6 &&
        a.ok === 1 &&
        a.nonStrict === 1 &&
        a.informational === 1 &&
        a.unimplemented === 1 &&
        a.failed === 2,
    );
    assert(a.failedCases.join(",") === "5.1,6.4.1", a.failedCases.join(","));
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
});

test("an index without the agent, or that isn't JSON, is an error naming it", () => {
  let said = "";
  try {
    tally(INDEX, "fish-thread");
  } catch (e) {
    said = (e as { message: string }).message;
  }
  assert(said.includes("'fish-thread'"), said);
  said = "";
  try {
    tally("<html>", "fish-none");
  } catch (e) {
    said = (e as { message: string }).message;
  }
  assert(said.includes("isn't readable"), said);
});

test("h2spec's summary line is read, and output without one is an error", () => {
  try {
    const h = summary(
      "...\nFinished in 66.7687 seconds\n146 tests, 111 passed, 1 skipped, 34 failed\n",
    );
    assert(
      h.tests === 146 && h.passed === 111 && h.skipped === 1 && h.failed === 34,
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  let said = "";
  try {
    summary("connection refused");
  } catch (e) {
    said = (e as { message: string }).message;
  }
  assert(said.includes("no summary"), said);
});

test("the table has a row per sanitizer, with a dash for a suite that didn't run and why", () => {
  const runs: Run[] = [
    {
      sanitizer: "none",
      error: "",
      reports: 0,
      h2spec: { tests: 146, passed: 145, skipped: 1, failed: 0 },
    },
    { sanitizer: "thread", error: "the build failed: no", reports: 0 },
  ];
  const lines = table(runs).trim().split("\n");
  assert(lines.length === 3, table(runs));
  assert(
    lines[1]!.startsWith("none") &&
      lines[1]!.includes("145/1/0 of 146") &&
      lines[1]!.includes(" - "),
    lines[1]!,
  );
  assert(
    lines[2]!.startsWith("thread") &&
      lines[2]!.endsWith("(the build failed: no)"),
    lines[2]!,
  );
});
