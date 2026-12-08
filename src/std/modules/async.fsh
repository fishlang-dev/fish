// What withTimeout throws when its future runs past the time it was given, worded as p-timeout's.
export class TimeoutError extends Error {
  ms: i64;
  constructor(ms: i64) {
    super("Promise timed out after " + String(ms) + " milliseconds");
    this.name = "TimeoutError";
    this.ms = ms;
  }
}

// Told apart from any value a future gives, null included, by instanceof.
class Expired {}
async function expire(ms: i64): Promise<Expired> {
  await sleep(ms);
  return new Expired();
}
// Promise.race takes calls, so a future given as a value is awaited in one.
async function settle<T>(future: Promise<T>): Promise<{ value: T }> {
  const value = await future;
  return { value };
}
async function finish(future: Promise<void>): Promise<boolean> {
  await future;
  return true;
}

// What future gives, if it finishes within ms milliseconds; past them it is dropped, which stops
// it at the await it was waiting on, and a TimeoutError is thrown.
export async function withTimeout<T>(future: Promise<T>, ms: i64): Promise<T> throws TimeoutError {
  const r = await Promise.race([settle<T>(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
  return r.value;
}

// withTimeout for a future giving nothing: a type parameter can't stand for void yet.
export async function withTimeoutVoid(future: Promise<void>, ms: i64): Promise<void> throws TimeoutError {
  const r = await Promise.race([finish(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
}
