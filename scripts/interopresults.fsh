// What scripts/interop.fsh reads from Autobahn's and h2spec's reports, and the summary it writes.

// One Autobahn case as its index.json records it; the rest of the record is left unread.
type Case = { behavior: string; behaviorClose: string };

// Autobahn's verdicts for one server: how many cases got each behavior, and the cases that failed.
export type Autobahn = {
  cases: i64;
  ok: i64;
  nonStrict: i64;
  informational: i64;
  unimplemented: i64;
  failed: i64;
  failedCases: string[];
};
export type H2spec = { tests: i64; passed: i64; skipped: i64; failed: i64 };
// One build of the server under one sanitizer (`none` for a plain build). `error` says why a part
// didn't run; `reports` counts the sanitizer's reports while the suites ran.
export type Run = {
  sanitizer: string;
  error: string;
  reports: i64;
  autobahn?: Autobahn;
  h2spec?: H2spec;
};
export type Results = { fishc: string; date: string; runs: Run[] };

// A case fails when its behavior or its closing behavior did, as Autobahn's own report counts it.
/** @throws {Error} */
export function tally(index: string, agent: string): Autobahn {
  let parsed: { [agent: string]: { [id: string]: Case } } = {};
  try {
    parsed = JSON.parse<{ [agent: string]: { [id: string]: Case } }>(index);
  } catch (e) {
    throw new Error(
      `Autobahn's index.json isn't readable: ${(e as { message: string }).message}`,
    );
  }
  const cases = parsed[agent];
  if (cases === undefined)
    throw new Error(`Autobahn's index.json has no results for '${agent}'`);
  let out: Autobahn = {
    cases: 0,
    ok: 0,
    nonStrict: 0,
    informational: 0,
    unimplemented: 0,
    failed: 0,
    failedCases: [],
  };
  for (const [id, c] of Object.entries(cases!)) {
    out.cases++;
    if (c.behavior === "FAILED" || c.behaviorClose === "FAILED") {
      out.failed++;
      out.failedCases.push(id);
    } else if (c.behavior === "OK") out.ok++;
    else if (c.behavior === "NON-STRICT") out.nonStrict++;
    else if (c.behavior === "INFORMATIONAL") out.informational++;
    else if (c.behavior === "UNIMPLEMENTED") out.unimplemented++;
  }
  out.failedCases.sort();
  return out;
}

// h2spec's last summary line, as in `146 tests, 111 passed, 1 skipped, 34 failed`.
/** @throws {Error} */
export function summary(output: string): H2spec {
  const m = /(\d+) tests, (\d+) passed, (\d+) skipped, (\d+) failed/.exec(
    output,
  );
  if (m === null) throw new Error("h2spec printed no summary line");
  return {
    tests: parseInt(m[1]!)!,
    passed: parseInt(m[2]!)!,
    skipped: parseInt(m[3]!)!,
    failed: parseInt(m[4]!)!,
  };
}

// The results as a table, one row per sanitizer.
export function table(runs: Ref<Run[]>): string {
  let out =
    "sanitizer   autobahn (ok/non-strict/info/unimpl/failed of cases)   h2spec (passed/skipped/failed of tests)   reports\n";
  for (const r of runs) {
    const ab =
      r.autobahn === undefined
        ? "-"
        : `${r.autobahn!.ok}/${r.autobahn!.nonStrict}/${r.autobahn!.informational}/${r.autobahn!.unimplemented}/${r.autobahn!.failed} of ${r.autobahn!.cases}`;
    const h2 =
      r.h2spec === undefined
        ? "-"
        : `${r.h2spec!.passed}/${r.h2spec!.skipped}/${r.h2spec!.failed} of ${r.h2spec!.tests}`;
    out += `${r.sanitizer.padEnd(12)}${ab.padEnd(55)}${h2.padEnd(42)}${r.reports}`;
    if (r.error !== "") out += `  (${r.error})`;
    out += "\n";
  }
  return out;
}
