// `fishc test --reporter`'s JUnit and JSON documents, rendered from a run's records.
import { testReport, xmlText, type TestRecord } from "../../src/testreport.fsh";
import { same } from "./support.fsh";

function records(): TestRecord[] {
  return [
    { file: "src/a.fsh", name: "adds", status: "passed", ms: 12.0 },
    {
      file: "src/b.fsh",
      name: "fails <badly>",
      status: "failed",
      ms: 3.0,
      output:
        "panicked at \x1b[31msrc/b.fsh\x1b[0m:2:3:\nassertion failed & more\n",
    },
    {
      file: "src/a.fsh",
      name: "waits",
      status: "skipped",
      reason: "no tool on PATH",
    },
    { file: "src/a.fsh", name: "later", status: "todo" },
    {
      file: "src/b.fsh",
      name: "sometimes",
      status: "flaky",
      ms: 5.0,
      output: "boom\n",
      reason: "failed 1 of 3 runs",
    },
  ];
}

test("the JUnit report groups tests by file, with failures, skips and escaped text", () => {
  const want = `<?xml version="1.0" encoding="UTF-8"?>
<testsuites name="fishc test" tests="5" failures="2" errors="0" skipped="2" time="0.020">
  <testsuite name="src/a.fsh" tests="3" failures="0" errors="0" skipped="2" time="0.012">
    <testcase name="adds" classname="src/a.fsh" time="0.012"/>
    <testcase name="waits" classname="src/a.fsh" time="0.000">
      <skipped message="no tool on PATH"/>
    </testcase>
    <testcase name="later" classname="src/a.fsh" time="0.000">
      <skipped message="todo"/>
    </testcase>
  </testsuite>
  <testsuite name="src/b.fsh" tests="2" failures="2" errors="0" skipped="0" time="0.008">
    <testcase name="fails &lt;badly&gt;" classname="src/b.fsh" time="0.003">
      <failure message="failed">panicked at src/b.fsh:2:3:
assertion failed &amp; more
</failure>
    </testcase>
    <testcase name="sometimes" classname="src/b.fsh" time="0.005">
      <failure message="failed 1 of 3 runs">boom
</failure>
    </testcase>
  </testsuite>
</testsuites>
`;
  same(testReport("junit", records(), 20), want, "the JUnit report");
});

test("the JSON report counts each status and keeps only the fields a test has", () => {
  const want =
    '{"version":1,"passed":1,"failed":1,"flaky":1,"skipped":1,"todo":1,"durationMs":20,"tests":[' +
    '{"file":"src/a.fsh","name":"adds","status":"passed","durationMs":12},' +
    '{"file":"src/b.fsh","name":"fails <badly>","status":"failed","durationMs":3,"output":"panicked at \\u001b[31msrc/b.fsh\\u001b[0m:2:3:\\nassertion failed & more\\n"},' +
    '{"file":"src/a.fsh","name":"waits","status":"skipped","reason":"no tool on PATH"},' +
    '{"file":"src/a.fsh","name":"later","status":"todo"},' +
    '{"file":"src/b.fsh","name":"sometimes","status":"flaky","durationMs":5,"output":"boom\\n","reason":"failed 1 of 3 runs"}]}\n';
  same(testReport("json", records(), 20), want, "the JSON report");
});

test("a seed is part of a JUnit test's name and a JSON string, and an empty run is still a document", () => {
  const seeded: TestRecord[] = [
    {
      file: "src/a.fsh",
      name: "races",
      status: "passed",
      ms: 1.0,
      seed: (1844674407370955161 as u64) * (10 as u64) + (5 as u64),
    },
  ];
  assert(
    testReport("junit", seeded, 1).includes(
      '<testcase name="races (seed 18446744073709551615)"',
    ),
    "the seeded name",
  );
  assert(
    testReport("json", seeded, 1).includes('"seed":"18446744073709551615"'),
    "the seed as a string",
  );
  same(
    testReport("junit", [], 0),
    '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites name="fishc test" tests="0" failures="0" errors="0" skipped="0" time="0.000">\n</testsuites>\n',
    "an empty JUnit report",
  );
  same(
    testReport("json", [], 0),
    '{"version":1,"passed":0,"failed":0,"flaky":0,"skipped":0,"todo":0,"durationMs":0,"tests":[]}\n',
    "an empty JSON report",
  );
});

test("XML text drops the control characters XML forbids and escapes markup", () => {
  same(
    xmlText("a\x00b\x07c\td\ne\r'\"\x1b[1;32mf\x1b[0m"),
    "abc\td\ne\r&apos;&quot;f",
    "the text",
  );
});
