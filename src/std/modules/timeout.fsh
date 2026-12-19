// The status and body a request past its deadline gets: 503 by default, as connect-timeout
// answers; Hono's timeout middleware answers 504.
export type TimeoutOptions = { status?: i64; body?: string };

// A Router middleware giving the rest of the chain ms milliseconds: past them the request's signal
// aborts, the chain's future is dropped, and the client gets the timeout response. The handler's
// own awaits stop there; a task it spawned stops only if it watches req.signal.
export function timeout(
  ms: i64,
  options: TimeoutOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const limit = ms < 1 ? 1 : ms;
  const status = options.status ?? 503;
  const body = options.body ?? "Service Unavailable";
  return async (req, next) => {
    const deadline = new AbortController();
    req.signal = AbortSignal.any([req.signal.clone(), deadline.signal]);
    const res = await Promise.race([next(req), sleep(limit)]);
    if (res !== null) return res;
    deadline.abort();
    return new Response(body.clone(), { status });
  };
}
