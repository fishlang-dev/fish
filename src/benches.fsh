import type { Compilation } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Loaded, Module } from "./modules.fsh";
import { renameIn } from "./scoping.fsh";
import { liftedTest } from "./tests.fsh";
import type { Ids } from "./nodes.fsh";
import { parse, type Expr, type Stmt } from "./parser.fsh";

// Top-level `bench("name", () => { ... })` blocks: left out of every build, lifted into functions
// of their own file for `fishc bench` and the language server, and timed by a generated harness
// built with optimizations.

export type Bench = {
  name: string;
  module: { file: string; path: string };
  index: usize;
};

type Found = { name: string; start: usize; end: usize };

// The benchmark a top-level statement is, or undefined when it isn't a `bench(...)` call.
/** @throws {CompileError} */
export function benchOf(s: Ref<Stmt>): Found | undefined {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "ident" ||
    s.expr.callee.name !== "bench"
  )
    return undefined;
  const args: Ref<Expr[]> = s.expr.args;
  if (
    args.length !== 2 ||
    s.expr.typeArgs.length > 0 ||
    s.expr.optional ||
    args[0]!.kind !== "string"
  )
    throw catalogued("E1106", "benches.shape", [], s.expr.start, s.expr.end);
  const name: Ref<Expr> = args[0]!;
  const body: Ref<Expr> = args[1]!;
  if (name.kind !== "string") return undefined;
  if (body.kind !== "arrow" && body.kind !== "function")
    throw catalogued("E1106", "benches.shape", [], s.expr.start, s.expr.end);
  if (body.kind === "function" && body.generator)
    throw catalogued("E1106", "benches.shape", [], body.start, body.end);
  if (body.typeParams.length > 0 || body.params.length > 0)
    throw catalogued("E1106", "benches.shape", [], body.start, body.end);
  // An await's time is mostly the executor's, which a loop of calls wouldn't measure fairly.
  if (body.async)
    throw catalogued("E1106", "benches.async", [], body.start, body.end);
  if (/[\n\r]/.test(name.value))
    throw catalogued("E1106", "benches.nameLine", [], name.start, name.end);
  return { name: name.value, start: name.start, end: name.end };
}

// Leaves every file's benchmarks out, as every build does before checking.
/** @throws {CompileError} */
export function stripBenches(loaded: Mut<Loaded>) {
  for (let at: usize = 0; at < loaded.modules.length; at++) {
    const m: Mut<Module> = loaded.modules[at]!;
    // Every statement is looked at before any moves, so a refusal leaves the file as it was.
    let benches: boolean[] = [];
    for (const s of m.statements) benches.push(benchOf(s) !== undefined);
    if (!benches.includes(true)) continue;
    let kept: Stmt[] = [];
    m.statements.reverse();
    for (let i: usize = 0; m.statements.length > 0; i++) {
      const s = m.statements.pop()!;
      if (!benches[i]!) kept.push(s);
    }
    m.statements = kept;
    m.stripped = true;
  }
}

// The function a benchmark is lifted into. Linking renames a qualified name only up to its first
// dot, so the symbol holds none.
function benchSymbol(name: string): string {
  return `bench ${JSON.stringify(name).replaceAll(".", "\\u002e")}`;
}

// Turns each benchmark of the files at `paths`, in that order, into a function of its own file,
// `bench "name"`, which no program can write and which throws Error, so a body may throw. Names
// are unique across the files; a second use of one is refused.
/** @throws {CompileError | Error} */
export function liftBenches(
  compilation: Mut<Compilation>,
  modules: Mut<Module[]>,
  paths: Ref<string[]>,
): Bench[] {
  let benches: Bench[] = [];
  for (const path of paths) {
    const at = modules.findIndex((m) => m.path === path);
    if (at < 0) continue;
    const module: Mut<Module> = modules[at as usize]!;
    let symbols: (string | undefined)[] = [];
    for (const s of module.statements) {
      const found = benchOf(s);
      if (found === undefined) {
        symbols.push(undefined);
        continue;
      }
      const name = found.name;
      const twin = benches.find((b) => b.name === name);
      if (twin !== undefined)
        throw catalogued(
          "E1106",
          "benches.sameName",
          [name, twin.module.file],
          found.start,
          found.end,
        );
      benches.push({
        name,
        module: { file: module.file, path: module.path },
        index: benches.length,
      });
      const symbol = benchSymbol(name);
      compilation.names.madeUp.set(symbol, `the benchmark '${name}'`);
      symbols.push(symbol);
    }
    let statements: Stmt[] = [];
    module.statements.reverse();
    for (let i: usize = 0; module.statements.length > 0; i++) {
      const s = module.statements.pop()!;
      const symbol = symbols[i];
      if (symbol === undefined) statements.push(s);
      else statements.push(liftedTest(compilation.ids, symbol, s));
    }
    module.statements = statements;
  }
  return benches;
}

// How long a benchmark warms up before it is measured, and how long one sample takes at least, in
// milliseconds; how many samples are taken, and the time after which a slow benchmark stops at
// fewer, though never fewer than MIN_SAMPLES.
const WARMUP = 300;
const SAMPLE = 10;
const SAMPLES = 50;
const MIN_SAMPLES = 5;
const MEASURE_LIMIT = 5000;
// Iterations per sample double through the warmup until a sample takes SAMPLE, up to this many,
// which a body optimized away entirely would otherwise pass.
const MAX_ITERATIONS = 1073741824;

// The statistics a run prints, one line per benchmark: the median time per iteration, the mean and
// its standard deviation, the fastest and slowest sample, and how many samples of how many
// iterations each.
const REPORT = `function __benchTime(ns: f64): string {
  if (ns < 1000) return \`\${ns.toFixed(2)} ns\`;
  if (ns < 1000000) return \`\${(ns / 1000).toFixed(2)} µs\`;
  if (ns < 1000000000) return \`\${(ns / 1000000).toFixed(2)} ms\`;
  return \`\${(ns / 1000000000).toFixed(2)} s\`;
}

function __benchReport(name: string, samples: f64[], iterations: i64, raw: boolean): void {
  if (raw) {
    let parts: string[] = [];
    for (const s of samples) parts.push(\`\${s}\`);
    console.log(\`__FISH_BENCH_RECORD__\\t\${iterations}\\t\${parts.join(",")}\\t\${name}\`);
    return;
  }
  samples.sort((a, b) => a - b);
  const n = samples.length;
  let sum = 0.0;
  for (const s of samples) sum += s;
  const mean = sum / (n as f64);
  let squares = 0.0;
  for (const s of samples) squares += (s - mean) * (s - mean);
  const deviation = n > 1 ? Math.sqrt(squares / ((n - 1) as f64)) : 0.0;
  const median = n % 2 === 1 ? samples[(n - 1) / 2] : (samples[n / 2 - 1] + samples[n / 2]) / 2;
  console.log(\`\${name}: \${__benchTime(median)}/iter (mean \${__benchTime(mean)} ± \${__benchTime(deviation)}, min \${__benchTime(samples[0])}, max \${__benchTime(samples[n - 1])}, \${n} samples of \${iterations})\`);
}
`;

// The harness's `main`. Given `--list`, it prints the benchmarks' names, one per line, in order;
// given indexes (optionally preceded by `--raw`), it runs those benchmarks one after another and
// prints each one's statistics or raw sample records. A benchmark's function is reached as
// `name-fsh<n>`, the name file n declares, which no program can write.
/** @throws {CompileError} */
export function benchHarnessMain(
  ids: Mut<Ids>,
  benches: Ref<Bench[]>,
  modules: Ref<Module[]>,
): Stmt[] {
  const call = (b: Ref<Bench>) => `__bench${b.index}`;
  const runs = benches.map(
    (b) => `function __benchRun${b.index}(raw: boolean): void throws Error {
  let iterations: i64 = 1;
  const warm = performance.now();
  while (performance.now() - warm < ${WARMUP} && iterations < ${MAX_ITERATIONS}) {
    const began = performance.now();
    for (let i: i64 = 0; i < iterations; i++) ${call(b)}();
    if (performance.now() - began < ${SAMPLE}) iterations *= 2;
  }
  let samples: f64[] = [];
  const measuring = performance.now();
  while (samples.length < ${SAMPLES} && (samples.length < ${MIN_SAMPLES} || performance.now() - measuring < ${MEASURE_LIMIT})) {
    const began = performance.now();
    for (let i: i64 = 0; i < iterations; i++) ${call(b)}();
    samples.push(((performance.now() - began) * 1000000) / (iterations as f64));
  }
  __benchReport(${JSON.stringify(`${b.module.file} > ${b.name}`)}, samples, iterations, raw);
}
`,
  );
  const dispatch = benches.map(
    (b, i) =>
      `    ${i > 0 ? "else " : ""}if (which === "${b.index}") __benchRun${b.index}(raw);\n`,
  );
  const text = `${REPORT}
${runs.join("\n")}
function main(): void throws Error {
  if (argv.length > 2 && argv[2] === "--list") {
${benches.map((b) => `    console.log(${JSON.stringify(b.name)});\n`).join("")}    return;
  }
  let raw = false;
  let start: usize = 2;
  if (argv.length > 2 && argv[2] === "--raw") {
    raw = true;
    start = 3;
  }
  for (const which of argv.slice(start)) {
${dispatch.join("")}    else {
      console.error(\`no benchmark numbered '\${which}'; run one by its index, or list them with --list\`);
      exit(2);
    }
  }
}
`;
  let made = parse(text, ids);
  let named = new Map<string, string>();
  for (const b of benches)
    named.set(
      call(b),
      `${benchSymbol(b.name)}-fsh${modules.findIndex((m) => m.path === b.module.path)}`,
    );
  renameIn(ids, made, (name) => named.get(name));
  return made;
}
