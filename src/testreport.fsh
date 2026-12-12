// `fishc test --reporter`: a run's results as one JUnit XML or JSON document, for CI.

export type ReportFormat = "junit" | "json";

export type TestStatus = "passed" | "failed" | "flaky" | "skipped" | "todo";

// One reported test. `ms` is how long it ran natively, summed over `--repeat`'s runs; `seed` the
// simulation seed it ran with; `output` what a failed or flaky test printed; `reason` why it
// skipped, or how many runs a flaky one failed.
export type TestRecord = {
  file: string;
  name: string;
  status: TestStatus;
  ms?: f64;
  seed?: u64;
  output?: string;
  reason?: string;
};

// The report of `records`, a run that took `ms` milliseconds.
export function testReport(
  format: ReportFormat,
  records: Ref<TestRecord[]>,
  ms: f64,
): string {
  return format === "junit" ? junit(records, ms) : json(records, ms);
}

function count(records: Ref<TestRecord[]>, status: TestStatus): usize {
  let n: usize = 0;
  for (const r of records) if (r.status === status) n++;
  return n;
}

function seconds(ms: f64): string {
  return (ms / 1000).toFixed(3);
}

// `text` as XML 1.0 character data or attribute value: markup escaped, and a terminal's colour
// escapes and the other control characters XML forbids dropped, since a parser rejects them.
export function xmlText(text: string): string {
  const plain = text
    .replace(/\x1b\[[0-?]*[ -\/]*[@-~]/g, "")
    .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
  return plain
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

// A test case's element: a failure holding the output for a failed or flaky test, `skipped` for a
// skipped or todo one.
function testcase(r: Ref<TestRecord>): string {
  const name = r.seed === undefined ? r.name : `${r.name} (seed ${r.seed!})`;
  const open = `    <testcase name="${xmlText(name)}" classname="${xmlText(r.file)}" time="${seconds(r.ms ?? 0)}"`;
  if (r.status === "passed") return `${open}/>\n`;
  if (r.status === "skipped" || r.status === "todo") {
    const why = r.status === "todo" ? "todo" : (r.reason ?? "");
    return `${open}>\n      <skipped${why === "" ? "" : ` message="${xmlText(why)}"`}/>\n    </testcase>\n`;
  }
  const message = r.status === "flaky" ? (r.reason ?? "flaky") : "failed";
  return `${open}>\n      <failure message="${xmlText(message)}">${xmlText(r.output ?? "")}</failure>\n    </testcase>\n`;
}

// A `<testsuite>` per file, in the order each file's first test was reported.
function junit(records: Ref<TestRecord[]>, ms: f64): string {
  let files: string[] = [];
  let seen = new Set<string>();
  for (const r of records) {
    if (seen.has(r.file)) continue;
    seen.add(r.file);
    files.push(r.file);
  }
  const failures = count(records, "failed") + count(records, "flaky");
  const skips = count(records, "skipped") + count(records, "todo");
  let out = `<?xml version="1.0" encoding="UTF-8"?>\n<testsuites name="fishc test" tests="${records.length}" failures="${failures}" errors="0" skipped="${skips}" time="${seconds(ms)}">\n`;
  for (const file of files) {
    const mine = records.filter((r) => r.file === file);
    let took: f64 = 0;
    for (const r of mine) took += r.ms ?? 0;
    const failed = count(mine, "failed") + count(mine, "flaky");
    const skipped = count(mine, "skipped") + count(mine, "todo");
    out += `  <testsuite name="${xmlText(file)}" tests="${mine.length}" failures="${failed}" errors="0" skipped="${skipped}" time="${seconds(took)}">\n`;
    for (const r of mine) out += testcase(r);
    out += "  </testsuite>\n";
  }
  return `${out}</testsuites>\n`;
}

function jsonRecord(r: Ref<TestRecord>): string {
  let out = `{"file":${JSON.stringify(r.file)},"name":${JSON.stringify(r.name)},"status":"${r.status}"`;
  if (r.ms !== undefined) out += `,"durationMs":${Math.round(r.ms!) as i64}`;
  if (r.seed !== undefined) out += `,"seed":"${r.seed!}"`;
  if (r.output !== undefined && r.output! !== "")
    out += `,"output":${JSON.stringify(r.output!)}`;
  if (r.reason !== undefined && r.reason! !== "")
    out += `,"reason":${JSON.stringify(r.reason!)}`;
  return `${out}}`;
}

function json(records: Ref<TestRecord[]>, ms: f64): string {
  const counts = `"passed":${count(records, "passed")},"failed":${count(records, "failed")},"flaky":${count(records, "flaky")},"skipped":${count(records, "skipped")},"todo":${count(records, "todo")}`;
  return `{"version":1,${counts},"durationMs":${Math.round(ms) as i64},"tests":[${records.map((r) => jsonRecord(r)).join(",")}]}\n`;
}
