import { analyze, type Job, type Result } from "../src/job.fsh";

test("analyze counts words and bytes", () => {
  const r = analyze({ id: 1, text: "one two\tthree\n" });
  assert(r.id === 1 && r.words === 3 && r.bytes === 14);
  const empty = analyze({ id: 2, text: "   " });
  assert(empty.words === 0 && empty.bytes === 3);
});

test("job and result round-trip cleanly as JSON", () => {
  try {
    const job: Job = { id: 10, text: "fish worker test" };
    const decoded = JSON.parse<Job>(JSON.stringify(job));
    const result = analyze(decoded);
    const out = JSON.parse<Result>(JSON.stringify(result));
    assert(out.id === 10 && out.words === 3 && out.bytes === 16);
  } catch (e) {
    throw new Error(`JSON round-trip failed: ${e.message}`);
  }
});
