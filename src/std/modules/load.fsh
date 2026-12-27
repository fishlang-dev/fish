// Load tests as k6 runs them, imported as std:load, and run by `fishc load scenario.fsh`: virtual
// users each call one function over and over, stages ramp how many users run, checks count what
// passed and failed, and the summary gives the iterations' latency by percentile.

export class LoadError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "LoadError";
  }
}

// Ramp to `target` users over `duration`, written as k6 writes it: "30s", "1m30s", "500ms", "2h".
export type Stage = { duration: string; target: i64 };
// As k6's options: `vus` users for `duration`, or `stages` starting from `vus` users (1 when not
// given). With neither a duration nor stages, each of the `vus` users runs once.
export type Options = { vus?: i64; duration?: string; stages?: Stage[] };

// A check's name and how often it passed and failed, in the order the names were first checked.
export type CheckCount = { name: string; passes: i64; fails: i64 };
// An error an iteration threw, and how often it was thrown.
export type ErrorCount = { message: string; count: i64 };

// What a run did: each iteration's time in milliseconds, sorted, the run's length in seconds,
// the most users that ran at once, and its checks and errors.
export type Summary = {
  durations: f64[];
  seconds: f64;
  vusMax: i64;
  checks: CheckCount[];
  errors: ErrorCount[];
};

const checked = new Lock<CheckCount[]>([]);

// Runs each named check on `res`, counting its pass or failure for the summary, as k6's check
// does; true when every one passed.
export function check(
  res: Ref<Response>,
  checks: Record<string, (r: Ref<Response>) => boolean>,
): boolean {
  let all = true;
  for (const [name, passes] of Object.entries(checks)) {
    const ok = passes(res);
    if (!ok) all = false;
    checked.update((counts): void => {
      let found = false;
      for (let i: usize = 0; i < counts.length; i++) {
        if (counts[i].name !== name) continue;
        if (ok) counts[i].passes += 1;
        else counts[i].fails += 1;
        found = true;
      }
      if (!found)
        counts.push({ name: name, passes: ok ? 1 : 0, fails: ok ? 0 : 1 });
    });
  }
  return all;
}

// A k6 duration in milliseconds: numbers each followed by h, m, s or ms, as "1m30s".
export function parseDuration(text: string): i64 throws LoadError {
  const units = /^(\d+(?:\.\d+)?)(ms|h|m|s)/;
  let rest = text.trim();
  let total = 0.0;
  if (rest.length === 0)
    throw new LoadError(
      `'${text}' isn't a duration; write one as k6 does, as "30s", "1m30s" or "500ms"`,
    );
  while (rest.length > 0) {
    const m = units.exec(rest);
    if (m === null)
      throw new LoadError(
        `'${text}' isn't a duration; write one as k6 does, as "30s", "1m30s" or "500ms"`,
      );
    const n = parseFloat(m![1]) ?? 0.0;
    const unit = m![2];
    total +=
      unit === "h"
        ? n * 3600000.0
        : unit === "m"
          ? n * 60000.0
          : unit === "s"
            ? n * 1000.0
            : n;
    rest = rest.slice(m![0].length as i64);
  }
  return Math.round(total) as i64;
}

type Plan = { start: i64; stages: { ms: i64; target: i64 }[]; once: boolean };

/** @throws {LoadError} */
function planOf(options: Ref<Options>): Plan {
  const vus = options.vus ?? 1;
  if (vus < 0)
    throw new LoadError(`'vus' is ${vus}; give a number of users from 0 up`);
  let stages: { ms: i64; target: i64 }[] = [];
  if (options.stages !== undefined) {
    for (const s of options.stages!) {
      if (s.target < 0)
        throw new LoadError(
          `a stage's target is ${s.target}; give a number of users from 0 up`,
        );
      stages.push({ ms: parseDuration(s.duration), target: s.target });
    }
    return { start: options.vus ?? 1, stages: stages, once: false };
  }
  if (options.duration !== undefined) {
    stages.push({ ms: parseDuration(options.duration!), target: vus });
    return { start: vus, stages: stages, once: false };
  }
  return { start: vus, stages: stages, once: true };
}

// How many users run `ms` into a plan: each stage ramps linearly from the last stage's target, or
// from the starting users, to its own. Past the last stage it gives -1.
function usersAt(plan: Ref<Plan>, ms: f64): i64 {
  let from = plan.start;
  let at = 0.0;
  for (const s of plan.stages) {
    const end = at + (s.ms as f64);
    if (ms < end)
      return s.ms === 0
        ? s.target
        : (Math.round(
            (from as f64) +
              (((s.target - from) as f64) * (ms - at)) / (s.ms as f64),
          ) as i64);
    from = s.target;
    at = end;
  }
  return -1;
}

// How many users `options` runs `ms` into the run, or -1 once it is over.
export function vusAt(options: Options, ms: f64): i64 throws LoadError {
  const plan = planOf(options);
  return usersAt(plan, ms);
}

type RunState = {
  wanted: Atomic<i64>;
  stop: Atomic<boolean>;
  live: Lock<boolean[]>;
  durations: Lock<f64[]>;
};

// An iteration catches what it throws and gives it to countError, since a callable's Promise
// can't throw.
type Iteration = () => Promise<void>;

const errored = new Lock<ErrorCount[]>([]);

// Counts an error an iteration threw for the summary, by its message.
export function countError(message: string): void {
  errored.update((errors): void => {
    for (let i: usize = 0; i < errors.length; i++) {
      if (errors[i].message === message) {
        errors[i].count += 1;
        return;
      }
    }
    errors.push({ message: message, count: 1 });
  });
}

// One virtual user: iterations one after another while its number is below the users wanted,
// the last one always finished, as k6 ramps users down.
async function user(
  iterate: Iteration,
  state: shared<RunState>,
  id: i64,
  once: boolean,
): Promise<void> {
  while (!state.stop.load() && id < state.wanted.load()) {
    const began = performance.now();
    await iterate();
    const took = performance.now() - began;
    state.durations.update((ds): void => {
      ds.push(took);
    });
    if (once) break;
  }
}

// A user in a task of its own, so a panic in an iteration ends only that user and is counted as
// an error; a run that still wants the user starts it again.
async function tracked(
  iterate: Iteration,
  state: shared<RunState>,
  id: i64,
  once: boolean,
): Promise<void> {
  try {
    await spawn(user(iterate, state.clone(), id, once)).join();
  } catch (e) {
    countError(e.message);
  }
  state.live.update((live): void => {
    live[id as usize] = false;
  });
}

// How often the run looks at how many users it wants.
const TICK_MS = 5;

// Runs `iterate` as `options` says, as many virtual users at once as the plan wants, and gives what
// the run did. Every iteration started is let finish.
export async function run(
  options: Options,
  iterate: Iteration,
): Promise<Summary> throws LoadError {
  const plan = planOf(options);
  let most = plan.start;
  for (const s of plan.stages) if (s.target > most) most = s.target;
  checked.update((counts): void => {
    counts.splice(0, counts.length as i64);
  });
  errored.update((errors): void => {
    errors.splice(0, errors.length as i64);
  });
  let live: boolean[] = [];
  for (let i = 0; i < most; i++) live.push(false);
  const state = shared<RunState>({
    wanted: new Atomic(plan.start),
    stop: new Atomic(false),
    live: new Lock(live),
    durations: new Lock<f64[]>([]),
  });
  const began = performance.now();
  let vusMax = 0;
  // A plan running each user once starts them all on the first look and never again.
  let first = true;
  while (true) {
    const wanted = plan.once
      ? plan.start
      : usersAt(plan, performance.now() - began);
    if (wanted < 0) break;
    state.wanted.store(wanted);
    const starting = state.live.update((live): i64[] => {
      let ids: i64[] = [];
      if (plan.once && !first) return ids;
      for (let i = 0; i < wanted; i++) {
        if (!live[i as usize]) {
          live[i as usize] = true;
          ids.push(i);
        }
      }
      return ids;
    });
    first = false;
    for (const id of starting)
      spawn(tracked(iterate.clone(), state.clone(), id, plan.once));
    const running = state.live.update((live): i64 => {
      let n = 0;
      for (const l of live) if (l) n++;
      return n;
    });
    if (running > vusMax) vusMax = running;
    if (plan.once && running === 0) break;
    await sleep(TICK_MS);
  }
  state.stop.store(true);
  while (state.live.update((live): boolean => live.includes(true)))
    await sleep(1);
  const seconds = (performance.now() - began) / 1000.0;
  let durations = state.durations.update((ds): f64[] => ds.clone());
  durations.sort((a, b) => a - b);
  const checks = checked.update((counts): CheckCount[] => counts.clone());
  const errors = errored.update((es): ErrorCount[] => es.clone());
  return {
    durations: durations,
    seconds: seconds,
    vusMax: vusMax,
    checks: checks,
    errors: errors,
  };
}

// The `p`th percentile of sorted values, between the two nearest ranks as k6 gives it; 0 for none.
export function percentile(sorted: Ref<f64[]>, p: f64): f64 {
  if (sorted.length === 0) return 0.0;
  const rank = (p / 100.0) * ((sorted.length - 1) as f64);
  const low = Math.floor(rank) as usize;
  const high = Math.ceil(rank) as usize;
  return sorted[low] + (sorted[high] - sorted[low]) * (rank - (low as f64));
}

function shown(ms: f64): string {
  if (ms < 1.0) return `${(ms * 1000.0).toFixed(0)}µs`;
  if (ms < 1000.0) return `${ms.toFixed(2)}ms`;
  return `${(ms / 1000.0).toFixed(2)}s`;
}

function row(name: string, value: string): string {
  return `  ${name}${".".repeat(24 - name.length)}: ${value}`;
}

// The summary as k6 prints its end of test: checks, iterations, their latency and errors.
export function report(s: Ref<Summary>): string {
  let lines: string[] = [];
  let passes = 0;
  let fails = 0;
  for (const c of s.checks) {
    passes += c.passes;
    fails += c.fails;
  }
  if (passes + fails > 0) {
    lines.push(
      row(
        "checks",
        `${(((passes as f64) * 100.0) / ((passes + fails) as f64)).toFixed(2)}% ${passes} passed, ${fails} failed`,
      ),
    );
    for (const c of s.checks)
      lines.push(
        `    ${c.fails === 0 ? "ok" : "FAIL"} ${c.name}: ${c.passes} passed, ${c.fails} failed`,
      );
  }
  const n = s.durations.length as i64;
  const rate = s.seconds > 0.0 ? (n as f64) / s.seconds : 0.0;
  lines.push(row("iterations", `${n} ${rate.toFixed(2)}/s`));
  let sum = 0.0;
  for (const d of s.durations) sum += d;
  const avg = n === 0 ? 0.0 : sum / (n as f64);
  const max = n === 0 ? 0.0 : s.durations[(n - 1) as usize];
  lines.push(
    row(
      "iteration_duration",
      `avg=${shown(avg)} min=${shown(percentile(s.durations, 0.0))} med=${shown(percentile(s.durations, 50.0))} max=${shown(max)} p(90)=${shown(percentile(s.durations, 90.0))} p(95)=${shown(percentile(s.durations, 95.0))} p(99)=${shown(percentile(s.durations, 99.0))}`,
    ),
  );
  let errors = 0;
  for (const e of s.errors) errors += e.count;
  lines.push(row("errors", `${errors}`));
  for (const e of s.errors) lines.push(`    ${e.count} x ${e.message}`);
  lines.push(row("vus_max", `${s.vusMax}`));
  return lines.join("\n");
}
