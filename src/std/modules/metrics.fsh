// Prometheus metrics, as prom-client has them: each metric registers its name once, for the life
// of the program, and metrics() renders every one in the text exposition format. A program that
// imports this and serves gets http_requests_total and http_request_duration_seconds, by method and
// status, recorded by serve. Values come first and labels second, as in inc(2, { method: "GET" }).
// While spans go to an OTLP collector, every metric also goes there with each batch, and every
// OTEL_METRIC_EXPORT_INTERVAL milliseconds (60000) while serving, unless OTEL_METRICS_EXPORTER is
// "none".
export type MetricOptions = { name: string; help: string; labelNames?: string[] };
// buckets are the upper bounds, increasing; Prometheus's defaults when not given.
export type HistogramOptions = { name: string; help: string; labelNames?: string[]; buckets?: number[] };

// The Content-Type the text exposition format is served with.
export const contentType = "text/plain; version=0.0.4; charset=utf-8";

// A value that only goes up, as a count of things done.
export class Counter {
  #family: i64;

  constructor(options: MetricOptions) {
    this.#family = __metricsRegister(options.name, options.help, "counter", options.labelNames, null);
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
    this.#family = __metricsRegister(options.name, options.help, "gauge", options.labelNames, null);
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
    this.#family = __metricsRegister(options.name, options.help, "histogram", options.labelNames, options.buckets);
  }

  observe(value: number, labels: Record<string, string> = {}): void {
    __metricsRecord(this.#family, labels, "observe", value);
  }
}

// Every metric registered, in the text exposition format, version 0.0.4.
export function metrics(): string {
  return __metricsRender();
}

// A handler answering with every metric, for a router's GET /metrics.
export async function metricsHandler(_req: Request): Promise<Response> {
  let res = new Response(__metricsRender());
  res.headers.set("content-type", contentType);
  return res;
}
