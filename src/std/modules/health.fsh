// Liveness and readiness endpoints, as Kubernetes probes them: `health(app, checks)` answers
// GET /healthz from the checks marked live and GET /readyz from all of them, each run at once with
// its own timeout (1000 ms unless given). Either answers 200 when every check passes and 503 with
// the failing ones named otherwise, and /readyz also answers 503 once serve stops accepting and
// drains, so a load balancer moves traffic away before the process exits.
export type HealthCheck = {
  name: string;
  run: () => Promise<boolean>;
  timeout?: i64;
  live?: boolean;
};

type Held = {
  name: string;
  run: () => Promise<boolean>;
  timeout: i64;
  live: boolean;
};

async function one(c: Held): Promise<string> {
  const raced = await Promise.race([c.run(), sleep(c.timeout)]);
  return raced === null
    ? "timed out after " + String(c.timeout) + "ms"
    : raced!
      ? "ok"
      : "failed";
}

async function answer(
  checks: shared<{ list: Held[] }>,
  live: boolean,
): Promise<Response> {
  let names: string[] = [];
  let runs: Promise<string>[] = [];
  for (const c of checks.list) {
    if (live && !c.live) continue;
    names.push(c.name.clone());
    // A check holding a closure can't be cloned whole, so its fields are.
    runs.push(
      one({
        name: c.name.clone(),
        run: c.run.clone(),
        timeout: c.timeout,
        live: c.live,
      }),
    );
  }
  const said = await Promise.all(runs);
  let parts: string[] = [];
  let status = "ok";
  for (let i: usize = 0; i < names.length; i++) {
    if (said[i] !== "ok") status = "fail";
    parts.push(JSON.stringify(names[i]) + ":" + JSON.stringify(said[i]));
  }
  if (!live && __serveDraining.load() > 0) status = "draining";
  let res = new Response(
    '{"status":"' + status + '","checks":{' + parts.join(",") + "}}",
    { status: status === "ok" ? 200 : 503 },
  );
  res.headers.set("content-type", "application/json");
  res.headers.set("cache-control", "no-store");
  return res;
}

export function health(router: Mut<Router>, checks: HealthCheck[] = []): void {
  let held: Held[] = [];
  for (const c of checks)
    held.push({
      name: c.name,
      run: c.run.clone(),
      timeout: c.timeout ?? 1000,
      live: c.live === true,
    });
  const all = shared({ list: held });
  const ready = all.clone();
  router.get("/healthz", async (_req) => await answer(all.clone(), true));
  router.get("/readyz", async (_req) => await answer(ready.clone(), false));
}
