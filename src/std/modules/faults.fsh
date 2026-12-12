import { Random } from "std:random";

// One fault: the requests it applies to, by path (Router's ':name' and last '*' segments) and
// method, none meaning every one; the percentage of those it fires on, all by default; and what it
// does when it fires: waits latencyMs, then answers with status and body, or drops the connection.
export type FaultRule = {
  path?: string;
  method?: string;
  percent?: f64;
  latencyMs?: i64;
  status?: i64;
  body?: string;
  drop?: boolean;
};

// The rules, checked in order; the seed the percentages are drawn with, so a run can be repeated;
// and the environment variable that must be set, and not empty, for any of it to happen.
export type FaultOptions = { rules: FaultRule[]; seed?: i64; env?: string };

// A Router middleware injecting latency, errors and dropped connections. Unless the guard
// variable, FISH_FAULTS by default, is set when it is made, it only runs the next handler. Each
// rule matching a request draws once: a hit adds its latency, and the first with drop or a status
// ends the request once the latency is waited; a request no rule ends goes on to the next handler.
export function faults(
  options: FaultOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const guard = process.env[options.env ?? "FISH_FAULTS"] ?? "";
  if (guard === "") return async (req, next) => await next(req);
  let paths: string[][] = [];
  for (const rule of options.rules) {
    const path = rule.path;
    paths.push(
      path === null
        ? []
        : (path.startsWith("/") ? path : "/" + path).split("/"),
    );
  }
  const state = shared({
    rules: options.rules,
    paths,
    rng: new Lock(new Random(options.seed ?? Date.now())),
  });
  return async (req, next) => {
    const have = req.path.split("/");
    const hit = state.rng.update((rng) =>
      __faultHit(state.rules, state.paths, rng, req.method, have),
    );
    if (hit.wait > 0) await sleep(hit.wait);
    if (hit.drop) return Response.__drop();
    if (hit.status !== 0) return new Response(hit.body, { status: hit.status });
    return await next(req);
  };
}

type __FaultHit = { wait: i64; drop: boolean; status: i64; body: string };

// What the rules do to a request: the latency to wait, then a drop, a status (0 for none) or the
// next handler.
function __faultHit(
  rules: Ref<FaultRule[]>,
  paths: Ref<string[][]>,
  rng: Mut<Random>,
  method: string,
  have: Ref<string[]>,
): __FaultHit {
  let wait: i64 = 0;
  for (let i: usize = 0; i < rules.length; i++) {
    const want = rules[i].method;
    if (want !== null && want.toUpperCase() !== method) continue;
    if (
      rules[i].path !== null &&
      Router.match(paths[i], have, false, true) === null
    )
      continue;
    if (rng.random() * 100.0 >= (rules[i].percent ?? 100.0)) continue;
    wait += rules[i].latencyMs ?? 0;
    if (rules[i].drop ?? false)
      return { wait, drop: true, status: 0, body: "" };
    const status = rules[i].status;
    if (status !== null)
      return {
        wait,
        drop: false,
        status,
        body: rules[i].body ?? "Injected fault",
      };
  }
  return { wait, drop: false, status: 0, body: "" };
}
