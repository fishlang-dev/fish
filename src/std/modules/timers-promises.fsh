// The loader links each call to the function its shape names: a value given, or options, since a
// type parameter can't stand for void and only a wait given options throws. An `undefined` value
// is dropped, so `setTimeout(ms, undefined, { signal })` is setTimeoutAbortable(ms, { signal }).
export type TimerOptions = { signal?: AbortSignal };

// Node's delay: below 1 is 1.
function period(delay: i64): i64 {
  return delay < 1 ? 1 : delay;
}

export async function setTimeout(delay: i64 = 1): Promise<void> {
  await sleep(period(delay));
}

export async function setTimeoutAbortable(
  delay: i64,
  options: TimerOptions,
): Promise<void> throws AbortError {
  const signal = options.signal;
  if (signal === undefined) await sleep(period(delay));
  else await sleep(period(delay), signal.clone());
}

export async function setTimeoutValue<T>(delay: i64, value: T): Promise<T> {
  await sleep(period(delay));
  return value;
}

export async function setTimeoutValueAbortable<T>(
  delay: i64,
  value: T,
  options: TimerOptions,
): Promise<T> throws AbortError {
  await setTimeoutAbortable(delay, options);
  return value;
}

// Ticks due at fixed multiples of the delay, so a consumer that falls behind gets the missed ones
// back to back, as Node's queued ticks. An abort ends the iteration, as std:fs/promises' watch
// does: a generator that throws has a type no parameter can name.
async function* ticks<T>(
  delay: i64,
  value: T,
  signal: AbortSignal,
): AsyncGenerator<T> {
  const every = period(delay) as f64;
  let due = performance.now() + every;
  while (!signal.aborted) {
    const wait = Math.ceil(due - performance.now());
    try {
      await sleep(wait > 0 ? (wait as i64) : 0, signal.clone());
    } catch (_e) {
      return;
    }
    due += every;
    yield value.clone();
  }
}

export function setInterval(
  delay: i64 = 1,
  options: TimerOptions = {},
): AsyncGenerator<undefined> {
  return ticks<undefined>(
    delay,
    undefined,
    options.signal ?? new AbortController().signal,
  );
}

export function setIntervalValue<T>(
  delay: i64,
  value: T,
  options: TimerOptions = {},
): AsyncGenerator<T> {
  return ticks<T>(delay, value, options.signal ?? new AbortController().signal);
}
