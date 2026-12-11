declare function fsh_rt_exit(code: i64): void;
// Under `fishc fuzz routes`, serve hands its handler to the route fuzzer instead of listening, and
// the program ends with the report: 1 when a route panicked or answered 500 or above.
function __platformServes(): boolean {
  return true;
}
function __fuzzEnv(name: string): i64 | null {
  let given = "";
  unsafe {
    const p = fsh_rt_getenv(cString(name));
    if (!p.isNull()) given = fromCString(p);
  }
  return given === "" ? null : parseInt(given);
}
async function __platformServe(
  _options: Ref<ServeOptions>,
  handler: ServeHandler,
): Promise<void> {
  const runs = __fuzzEnv("FISH_FUZZ_RUNS") ?? 100;
  const seed = (__fuzzEnv("FISH_FUZZ_SEED") ?? Date.now()) as u64;
  const report = await __fuzzRoutes(handler, runs, seed);
  console.log(__fuzzReportText(report, seed));
  unsafe {
    fsh_rt_exit(report.failures.length > 0 ? 1 : 0);
  }
}
