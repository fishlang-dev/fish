// What tsc and fishc report for one TypeScript conformance case, and how the two compare. Only
// whether a case is refused, and on which lines, is compared: the two compilers' messages and
// codes are their own.

// Line numbers in order, each once.
function distinct(lines: i64[]): i64[] {
  let out: i64[] = [];
  for (const n of lines) if (!out.includes(n)) out.push(n);
  out.sort((a, b) => a - b);
  return out;
}

// The lines a tsc baseline reports errors on in `file`, from its header lines
// `<file>(<line>,<col>): error TS<n>: ...`, which end at the first `====` line. No baseline is "".
export function tscLines(baseline: string, file: string): i64[] {
  let out: i64[] = [];
  for (const raw of baseline.split("\n")) {
    const line = raw.trimEnd();
    if (line.startsWith("====")) break;
    if (!line.startsWith(file + "(")) continue;
    const m = /^\((\d+),\d+\): error TS\d+:/.exec(
      line.slice(file.length as i64),
    );
    if (m !== null) out.push(parseInt(m![1]!) ?? 0);
  }
  return distinct(out);
}

// The lines fishc's check reports errors on, from `<path>:<line>:<col>: error[<code>]: ...`.
export function fishLines(output: string): i64[] {
  let out: i64[] = [];
  for (const line of output.split("\n")) {
    const m = /:(\d+):\d+: error(\[E\d+\])?: /.exec(line);
    if (m !== null) out.push(parseInt(m![1]!) ?? 0);
  }
  return distinct(out);
}

// The code of each error fishc reports, in order, `E????` for one without a code.
export function fishCodes(output: string): string[] {
  let out: string[] = [];
  for (const line of output.split("\n")) {
    const m = /:\d+:\d+: error(?:\[(E\d+)\])?: /.exec(line);
    if (m !== null) out.push(m![1] ?? "E????");
  }
  return out;
}

// How a case's results compare: both accept it, both refuse it, fishc refuses what tsc accepts, or
// fishc accepts what tsc refuses.
export function verdict(tsc: i64[], fish: i64[]): string {
  if (tsc.length === 0)
    return fish.length === 0 ? "both accept" : "fish refuses valid";
  return fish.length === 0 ? "fish misses errors" : "both refuse";
}

// How many of tsc's error lines fishc reports an error on too.
export function matched(tsc: i64[], fish: i64[]): i64 {
  let n: i64 = 0;
  for (const line of tsc) if (fish.includes(line)) n++;
  return n;
}
