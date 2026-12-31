// Prometheus metrics, as prom-client has them: each metric registers its name once, for the life
// of the program, and metrics() renders every one in the text exposition format. A program that
// imports this and serves gets http_requests_total and http_request_duration_seconds, by method and
// status, recorded by serve. Values come first and labels second, as in inc(2, { method: "GET" }).
// While spans go to an OTLP collector, every metric also goes there with each batch, and every
// OTEL_METRIC_EXPORT_INTERVAL milliseconds (60000) while serving, unless OTEL_METRICS_EXPORTER is
// "none".
declare function fsh_rt_budget_new(
  maxBytes: i64,
  maxTasks: i64,
  maxCpuMs: i64,
): i64;
declare function fsh_rt_budget_enter(budget: i64): void;
declare function fsh_rt_budget_current(): i64;
declare function fsh_rt_budget_cost(budget: i64, out: MutPtr<i64>): void;
declare function fsh_rt_budget_release(budget: i64): void;

export type MetricOptions = {
  name: string;
  help: string;
  labelNames?: string[];
};
// buckets are the upper bounds, increasing; Prometheus's defaults when not given.
export type HistogramOptions = {
  name: string;
  help: string;
  labelNames?: string[];
  buckets?: number[];
};

// The Content-Type the text exposition format is served with.
export const contentType = "text/plain; version=0.0.4; charset=utf-8";

// A value that only goes up, as a count of things done.
export class Counter {
  #family: i64;

  constructor(options: MetricOptions) {
    this.#family = __metricsRegister(
      options.name,
      options.help,
      "counter",
      options.labelNames,
      null,
    );
  }

  inc(value: number = 1, labels: Record<string, string> = {}): void {
    assert(value >= 0, "a counter can't go down");
    __metricsRecord(this.#family, labels, "inc", value);
  }
}

// A value that goes up and down, as a count of things in progress.
export class Gauge {
  #family: i64;

  constructor(options: MetricOptions) {
    this.#family = __metricsRegister(
      options.name,
      options.help,
      "gauge",
      options.labelNames,
      null,
    );
  }

  set(value: number, labels: Record<string, string> = {}): void {
    __metricsRecord(this.#family, labels, "set", value);
  }

  inc(value: number = 1, labels: Record<string, string> = {}): void {
    __metricsRecord(this.#family, labels, "inc", value);
  }

  dec(value: number = 1, labels: Record<string, string> = {}): void {
    __metricsRecord(this.#family, labels, "inc", -value);
  }
}

// Observations counted into buckets by size, as request durations, with their count and sum.
export class Histogram {
  #family: i64;

  constructor(options: HistogramOptions) {
    this.#family = __metricsRegister(
      options.name,
      options.help,
      "histogram",
      options.labelNames,
      options.buckets,
    );
  }

  observe(value: number, labels: Record<string, string> = {}): void {
    __metricsRecord(this.#family, labels, "observe", value);
  }
}

export type RenderOptions = {
  includeRuntime?: boolean;
};

// Every metric registered, in the text exposition format, version 0.0.4.
// Pass { includeRuntime: true } to include process and runtime health metrics.
export function metrics(options?: RenderOptions): string {
  return __metricsRender(options?.includeRuntime === true);
}

// A handler answering with every metric and runtime health, for a router's GET /metrics.
export async function metricsHandler(_req: Request): Promise<Response> {
  let res = new Response(__metricsRender(true));
  res.headers.set("content-type", contentType);
  return res;
}

// Builds a GET /metrics handler with configurable rendering (includeRuntime defaults to true).
export function createMetricsHandler(
  options?: RenderOptions,
): (req: Request) => Promise<Response> {
  const includeRuntime = options?.includeRuntime !== false;
  return async (_req: Request): Promise<Response> => {
    let res = new Response(__metricsRender(includeRuntime));
    res.headers.set("content-type", contentType);
    return res;
  };
}

// What a request, or a task measure() ran, has cost: the CPU its tasks' polls took, what they
// allocated, and the tasks it spawned besides its own.
export type Cost = {
  cpuMs: f64;
  allocations: i64;
  allocatedBytes: i64;
  tasks: i64;
};

// What the request this task serves, or the measure() it runs under, has cost so far, counting
// the tasks it spawned; null outside both. CPU counts polls that have ended, so not this one.
export function cost(): Cost | null {
  const budget = unsafe { fsh_rt_budget_current() };
  return budget === 0 ? null : costOf(budget);
}

function costOf(budget: i64): Cost {
  let c: i64[] = [0, 0, 0, 0];
  unsafe {
    fsh_rt_budget_cost(budget, mutPtrOf(c[0]));
  }
  return {
    cpuMs: Math.round((c[3] as f64) / 1000) / 1000,
    allocations: c[1],
    allocatedBytes: c[0],
    tasks: c[2],
  };
}

// The promise measure() is given, awaited in the task spawned for it, since a promise is lazy and
// runs where it is awaited.
async function measured<T>(work: Promise<T>): Promise<T> {
  return await work;
}

// Runs work as a task of its own and gives its value with what it and the tasks it spawned cost.
// Its costs are its own: inside a request they don't count toward the request's.
export async function measure<T>(
  work: Promise<T>,
): Promise<{ value: T; cost: Cost }> {
  const outer = unsafe { fsh_rt_budget_current() };
  const budget = unsafe { fsh_rt_budget_new(0, 0, 0) };
  unsafe {
    fsh_rt_budget_enter(budget);
  }
  const running = spawn(measured<T>(work));
  unsafe {
    fsh_rt_budget_enter(outer);
  }
  const value = await running;
  const spent = costOf(budget);
  unsafe {
    fsh_rt_budget_release(budget);
  }
  return { value, cost: spent };
}
