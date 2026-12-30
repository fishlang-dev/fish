// End-to-end tests for std:async's retry and circuitBreaker, compiled via src/
// and executed under FISH_LEAKS=1 so generic error inference and memory safety
// are both verified.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string, allowStderr = false): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-async-resilience-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    if (!allowStderr) same(err, "", `${name} stderr`);
    else assert(!err.includes("leak"), `${name} leaked memory:\n${err}`);
    assert(ran.status === 0, `${name} exit code`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test("retry infers error types, retries transient failures, honors retryIf and validates attempts", () => {
  const src = `
import { retry } from "std:async";

class NetError extends Error {
  retryable: boolean;
  code: i64;
  constructor(code: i64, retryable: boolean, message: string) {
    super(message);
    this.name = "NetError";
    this.code = code;
    this.retryable = retryable;
  }
}

async function main(): Promise<void> throws AbortError | NetError {
  const calls1 = shared({ n: new Atomic<i64>(0) });
  const c1 = calls1.clone();
  async function okJob(): Promise<string> {
    c1.n.add(1);
    return "first";
  }
  const r1 = await retry(() => okJob());
  assert(r1 === "first", "expected first");
  assert(calls1.n.load() === 1, "expected 1 call");

  // 2. Succeeds on 3rd attempt (default attempts = 3)
  const calls2 = shared({ n: new Atomic<i64>(0) });
  const c2 = calls2.clone();
  async function flakyJob(): Promise<i64> throws NetError {
    const k = c2.n.add(1) + 1;
    if (k < 3) throw new NetError(503, true, "try " + String(k));
    return k * 10;
  }
  const r2 = await retry(() => flakyJob());
  assert(r2 === 30, "expected 30");
  assert(calls2.n.load() === 3, "expected 3 calls");

  // 3. Exhausts attempts and rethrows final error
  const calls3 = shared({ n: new Atomic<i64>(0) });
  const c3 = calls3.clone();
  async function alwaysFails(): Promise<i64> throws NetError {
    const k = c3.n.add(1) + 1;
    throw new NetError(500 + k, true, "fail " + String(k));
  }
  let caught3 = "";
  try {
    await retry(() => alwaysFails(), { attempts: 2 });
    assert(false, "should have thrown");
  } catch (e) {
    if (e instanceof NetError) caught3 = e.message + ":" + String(e.code);
  }
  assert(caught3 === "fail 2:502", "expected fail 2:502, got " + caught3);
  assert(calls3.n.load() === 2, "expected 2 calls");

  // 4. retryIf stops early on non-retryable error
  const calls4 = shared({ n: new Atomic<i64>(0) });
  const c4 = calls4.clone();
  async function mixedFails(): Promise<i64> throws NetError {
    const k = c4.n.add(1) + 1;
    if (k === 1) throw new NetError(503, true, "transient");
    throw new NetError(400, false, "bad request");
  }
  let caught4 = "";
  try {
    await retry(() => mixedFails(), {
      attempts: 5,
      retryIf: (err: Ref<NetError>) => err.retryable,
    });
    assert(false, "should have thrown");
  } catch (e) {
    if (e instanceof NetError) caught4 = e.message;
  }
  assert(caught4 === "bad request", "expected bad request, got " + caught4);
  assert(calls4.n.load() === 2, "expected 2 calls before stopping");

  // 5. Invalid attempts <= 0 panics cleanly
  let panicked = false;
  try {
    await spawn(retry(async (): Promise<i64> => 1, { attempts: 0 })).join();
  } catch (e) {
    panicked = e.message.includes("retry's attempts must be at least 1");
  }
  assert(panicked, "expected panic for attempts: 0");

  console.log("ok");
}
`;
  same(runCompiled("retry_basics", src, true).trim(), "ok", "retry_basics");
});

test("retry supports fixed and exponential backoff, jitter toggle, and AbortSignal", () => {
  const src = `
import { retry } from "std:async";

class TempError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TempError";
  }
}

async function main(): Promise<void> throws AbortError | TempError {
  // 1. Exponential backoff with jitter: false -> 15 + 30 + 40 = 85ms
  const t0 = performance.now();
  try {
    await retry(
      async (): Promise<i64> throws TempError => {
        throw new TempError("nope");
      },
      { attempts: 4, backoff: { initial: 15, max: 40 }, jitter: false },
    );
    assert(false, "should have thrown");
  } catch (e) {
    assert(e instanceof TempError, "expected TempError");
  }
  const elapsedExp = performance.now() - t0;
  assert(
    elapsedExp >= 70,
    "expected >=70ms for 15+30+40ms backoff, got " + String(elapsedExp),
  );

  // 2. Fixed number backoff with jitter: false -> 15 + 15 = 30ms
  const t1 = performance.now();
  try {
    await retry(
      async (): Promise<i64> throws TempError => {
        throw new TempError("nope");
      },
      { attempts: 3, backoff: 15, jitter: false },
    );
  } catch (_e) {}
  const elapsedFixed = performance.now() - t1;
  assert(
    elapsedFixed >= 22,
    "expected >=22ms for 15+15ms fixed backoff, got " + String(elapsedFixed),
  );

  // 3. Default jitter (full jitter) runs and succeeds
  const tries = shared({ n: new Atomic<i64>(0) });
  const tr = tries.clone();
  const val = await retry(
    async (): Promise<i64> throws TempError => {
      const k = tr.n.add(1) + 1;
      if (k < 3) throw new TempError("retry");
      return 99;
    },
    { attempts: 3, backoff: { initial: 5, max: 20 } },
  );
  assert(val === 99, "expected 99");

  // 4. Signal already aborted before retry starts
  const ac1 = new AbortController();
  ac1.abort();
  const calls1 = shared({ n: new Atomic<i64>(0) });
  const c1 = calls1.clone();
  let aborted1 = false;
  try {
    await retry(
      async (): Promise<i64> => {
        c1.n.add(1);
        return 1;
      },
      { attempts: 3, signal: ac1.signal },
    );
  } catch (e) {
    aborted1 = e instanceof AbortError;
  }
  assert(aborted1, "expected AbortError for pre-aborted signal");
  assert(calls1.n.load() === 0, "fn must not be called when already aborted");

  // 5. Signal aborted during backoff wait
  const ac2 = new AbortController();
  const sig2 = ac2.signal;
  const aborter2 = spawn(async () => {
    await sleep(25);
    ac2.abort();
  });
  const t2 = performance.now();
  let aborted2 = false;
  try {
    await retry(
      async (): Promise<i64> throws TempError => {
        throw new TempError("wait");
      },
      { attempts: 3, backoff: 5000, jitter: false, signal: sig2 },
    );
  } catch (e) {
    aborted2 = e instanceof AbortError;
  }
  await aborter2;
  const elapsed2 = performance.now() - t2;
  assert(aborted2, "expected AbortError during backoff wait");
  assert(
    elapsed2 < 1000,
    "expected prompt abort during wait, took " + String(elapsed2),
  );

  // 6. Signal aborted while fn() is in-flight drops running call
  const ac3 = new AbortController();
  const sig3 = ac3.signal;
  const cleaned = shared({ n: new Atomic<i64>(0) });
  const cl = cleaned.clone();
  const aborter3 = spawn(async () => {
    await sleep(25);
    ac3.abort();
  });
  const t3 = performance.now();
  let aborted3 = false;
  try {
    await retry(
      async (): Promise<i64> => {
        try {
          await sleep(5000);
          return 42;
        } finally {
          cl.n.add(1);
        }
      },
      { attempts: 3, signal: sig3 },
    );
  } catch (e) {
    aborted3 = e instanceof AbortError;
  }
  await aborter3;
  const elapsed3 = performance.now() - t3;
  assert(aborted3, "expected AbortError during in-flight call");
  assert(
    elapsed3 < 1000,
    "expected prompt abort during in-flight call, took " + String(elapsed3),
  );
  assert(cleaned.n.load() === 1, "expected in-flight finally to run");

  console.log("ok");
}
`;
  same(
    runCompiled("retry_backoff_signal", src).trim(),
    "ok",
    "retry_backoff_signal",
  );
});

test("circuitBreaker transitions closed -> open -> half-open -> closed/open, enforces single trial, failIf and reset", () => {
  const src = `
import { circuitBreaker, CircuitBreaker, CircuitOpenError, withTimeout, TimeoutError } from "std:async";

class ServiceError extends Error {
  fatal: boolean;
  constructor(fatal: boolean, message: string) {
    super(message);
    this.name = "ServiceError";
    this.fatal = fatal;
  }
}

async function secondCall(
  b: Ref<CircuitBreaker<string, ServiceError>>,
): Promise<string> {
  await sleep(15);
  try {
    await b.run();
    return "ran";
  } catch (e) {
    if (e instanceof CircuitOpenError) return "blocked";
    return "other";
  }
}

async function main(): Promise<void> throws ServiceError | CircuitOpenError {
  // 1. Stays closed on success and non-consecutive failures, opens on consecutive failures
  const mode = shared({
    fail: new Atomic<boolean>(false),
    fatal: new Atomic<boolean>(true),
    calls: new Atomic<i64>(0),
    delayMs: new Atomic<i64>(0),
  });
  const m = mode.clone();
  const breaker = circuitBreaker(
    async (): Promise<string> throws ServiceError => {
      m.calls.add(1);
      const d = m.delayMs.load();
      if (d > 0) await sleep(d);
      if (m.fail.load()) throw new ServiceError(m.fatal.load(), "down");
      return "ok";
    },
    {
      failures: 2,
      cooldown: 60,
      failIf: (err: Ref<ServiceError>) => err.fatal,
    },
  );

  assert(breaker.state === "closed", "starts closed");
  assert((await breaker.run()) === "ok", "closed call succeeds");

  // 1 counted failure then 1 success resets consecutive count
  mode.fail.store(true);
  let sawServiceErr = false;
  try {
    await breaker.run();
  } catch (e) {
    sawServiceErr = e instanceof ServiceError;
  }
  assert(sawServiceErr, "expected ServiceError");
  assert(breaker.state === "closed", "still closed after 1 failure");

  mode.fail.store(false);
  assert((await breaker.run()) === "ok", "success resets consecutive count");

  // Uncounted error (failIf returns false) is rethrown and does not count
  mode.fail.store(true);
  mode.fatal.store(false);
  for (let i = 0; i < 4; i++) {
    let sawUncounted = false;
    try {
      await breaker.run();
    } catch (e) {
      sawUncounted = e instanceof ServiceError && !e.fatal;
    }
    assert(sawUncounted, "expected uncounted ServiceError");
  }
  assert(breaker.state === "closed", "uncounted errors do not open circuit");

  // 2 consecutive counted failures open the circuit
  mode.fatal.store(true);
  for (let i = 0; i < 2; i++) {
    try {
      await breaker.run();
    } catch (_e) {}
  }
  assert(breaker.state === "open", "circuit opens after 2 consecutive failures");

  // Fails fast with CircuitOpenError without calling fn
  const callsBeforeFastFail = mode.calls.load();
  let sawOpenErr = false;
  try {
    await breaker.run();
  } catch (e) {
    sawOpenErr = e instanceof CircuitOpenError;
  }
  assert(sawOpenErr, "expected CircuitOpenError while open");
  assert(
    mode.calls.load() === callsBeforeFastFail,
    "fn must not be called while open",
  );

  // Wait for cooldown -> transitions to half-open
  await sleep(75);
  assert(breaker.state === "half-open", "transitions to half-open after cooldown");

  // Concurrent second call while trial is in flight fails fast with CircuitOpenError
  mode.fail.store(false);
  mode.delayMs.store(60);
  const callsBeforeTrial = mode.calls.load();
  const [trialRes, secondRes] = await Promise.all([
    breaker.run(),
    secondCall(breaker),
  ]);
  assert(trialRes === "ok", "trial call succeeded");
  assert(secondRes === "blocked", "concurrent call blocked during half-open trial, got " + secondRes);
  assert(
    mode.calls.load() === callsBeforeTrial + 1,
    "only one trial call ran during half-open",
  );
  assert(breaker.state === "closed", "trial success closes circuit");

  // Re-open circuit and test trial failure -> re-opens with fresh cooldown
  mode.delayMs.store(0);
  mode.fail.store(true);
  mode.fatal.store(true);
  for (let i = 0; i < 2; i++) {
    try {
      await breaker.run();
    } catch (_e) {}
  }
  assert(breaker.state === "open", "re-opened after 2 failures");
  await sleep(75);
  assert(breaker.state === "half-open", "half-open again");

  // Uncounted failure during half-open does NOT wedge or re-open
  mode.fatal.store(false);
  try {
    await breaker.run();
  } catch (e) {
    assert(e instanceof ServiceError, "expected uncounted ServiceError");
  }
  assert(breaker.state === "half-open", "uncounted failure leaves half-open unwedged");

  // Dropped/timed-out trial during half-open does NOT wedge
  mode.delayMs.store(500);
  mode.fail.store(false);
  let timedOut = false;
  try {
    await withTimeout(breaker.run(), 20);
  } catch (e) {
    timedOut = e instanceof TimeoutError;
  }
  assert(timedOut, "expected TimeoutError");
  assert(breaker.state === "half-open", "dropped trial leaves half-open unwedged");

  // Counted failure during half-open re-opens circuit
  mode.delayMs.store(0);
  mode.fail.store(true);
  mode.fatal.store(true);
  try {
    await breaker.run();
  } catch (e) {
    assert(e instanceof ServiceError, "expected counted ServiceError");
  }
  assert(breaker.state === "open", "counted trial failure re-opens circuit");

  // reset() immediately restores closed state
  breaker.reset();
  assert(breaker.state === "closed", "reset restores closed");
  mode.fail.store(false);
  assert((await breaker.run()) === "ok", "call succeeds after reset");

  // Default failIf (omitted) counts all errors and infers E without type args
  const simple = circuitBreaker(
    async (): Promise<i64> throws ServiceError => {
      throw new ServiceError(false, "any error");
    },
    { failures: 1, cooldown: 50 },
  );
  try {
    await simple.run();
  } catch (e) {
    assert(e instanceof ServiceError, "expected ServiceError from simple breaker");
  }
  assert(simple.state === "open", "simple breaker opens on 1 error");

  console.log("ok");
}
`;
  same(
    runCompiled("circuit_breaker_lifecycle", src).trim(),
    "ok",
    "circuit_breaker_lifecycle",
  );
});
