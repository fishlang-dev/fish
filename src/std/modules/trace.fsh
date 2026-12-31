// OpenTelemetry trace sampler names, as OTEL_TRACES_SAMPLER accepts them.
export type TraceSampler =
  | "always_on"
  | "always_off"
  | "traceidratio"
  | "parentbased_always_on"
  | "parentbased_always_off"
  | "parentbased_traceidratio";

// endpoint is the collector's base URL, as OTEL_EXPORTER_OTLP_ENDPOINT is, and "" turns tracing
// off whatever the environment says; serviceName is the service the spans are from; batchDelay
// is the milliseconds finished spans wait to be sent together. What isn't given is read from
// the environment, or left as it is for batchDelay. exporter is OTEL_TRACES_EXPORTER's choice:
// "console" prints each span to stderr as it ends, for local development without a collector,
// "none" turns tracing off, "otlp" sends spans to the endpoint, and "memory" keeps them in the
// process for takeSpans, as a test asserting what a request traced wants. sampler and samplerArg
// mirror OTEL_TRACES_SAMPLER and OTEL_TRACES_SAMPLER_ARG (a ratio in [0.0, 1.0] for traceidratio
// and parentbased_traceidratio).
export type TracingOptions = {
  endpoint?: string;
  serviceName?: string;
  batchDelay?: i64;
  exporter?: "otlp" | "console" | "none" | "memory";
  sampler?: TraceSampler;
  samplerArg?: f64;
};

// A span the "memory" exporter kept: OTLP's kind (1 internal, 2 server, 3 client), its ids in
// lowercase hex with "" for a root's parent, when it started in Unix nanoseconds, and each
// attribute's value as text.
export type FinishedSpan = {
  name: string;
  kind: i64;
  spanId: string;
  parentSpanId: string;
  start: i64;
  attributes: Map<string, string>;
};

// One timed piece of work in a trace. It ends at end(), or where its scope does when it is
// bound with 'using', and is then sent to the collector with the batch it joins.
export class Span {
  #record: __traceRecord;
  // The context this span took over, to put back when it ends.
  #prior: i64[];
  #open: boolean;

  constructor(record: __traceRecord, prior: i64[], open: boolean) {
    this.#record = record;
    this.#prior = prior;
    this.#open = open;
  }

  // The ids as OTLP writes them, in lowercase hex, or "" where there is none: every id of a
  // span made while tracing is off, and a root span's parent.
  get traceId(): string {
    return this.#record.id === 0
      ? ""
      : __traceHex([this.#record.hi, this.#record.lo]);
  }

  get spanId(): string {
    return this.#record.id === 0 ? "" : __traceHex([this.#record.id]);
  }

  get parentSpanId(): string {
    return this.#record.parent === 0 ? "" : __traceHex([this.#record.parent]);
  }

  get sampled(): boolean {
    return (this.#record.flags & 1) !== 0;
  }

  // Adds an attribute; one set after the span ended or on an unsampled span is dropped.
  set(this: Mut<this>, key: string, value: string | i64 | boolean): void {
    if (this.#open && (this.#record.flags & 1) !== 0)
      this.#record.attributes.push({ key: key, value: value });
  }

  // Sets how the work went: "error", with what went wrong, or "ok". As OpenTelemetry has it, "ok"
  // is final, and a message is kept only with "error".
  setStatus(this: Mut<this>, code: "ok" | "error", message: string = ""): void {
    if (
      !this.#open ||
      (this.#record.flags & 1) === 0 ||
      this.#record.status === 1
    )
      return;
    this.#record.status = code === "ok" ? 1 : 2;
    this.#record.message = code === "error" ? message : "";
  }

  // Records something that happened at this moment of the span, with attributes of its own.
  addEvent(
    this: Mut<this>,
    name: string,
    attributes: Record<string, string | i64 | boolean> = {},
  ): void {
    if (!this.#open || (this.#record.flags & 1) === 0) return;
    let list: __traceAttribute[] = [];
    for (const [key, value] of Object.entries(attributes))
      list.push({ key: key, value: value });
    this.#record.events.push({
      name: name,
      time: __traceNow(),
      attributes: list,
    });
  }

  // Records an error as OpenTelemetry's "exception" event, with its name and message. The status
  // is left as it is, since the error may have been handled; setStatus("error") says it wasn't.
  recordError<E extends { name: string; message: string }>(
    this: Mut<this>,
    err: Ref<E>,
  ): void {
    if (!this.#open || (this.#record.flags & 1) === 0) return;
    const list: __traceAttribute[] = [
      { key: "exception.type", value: err.name.clone() },
      { key: "exception.message", value: err.message.clone() },
    ];
    this.#record.events.push({
      name: "exception",
      time: __traceNow(),
      attributes: list,
    });
  }

  // Ends the span, once: its parent is the current span again.
  end(this: Mut<this>): void {
    if (!this.#open) return;
    this.#open = false;
    if ((this.#record.flags & 1) === 0) {
      const now = __traceWords();
      if (
        now[2] === this.#record.id &&
        now[0] === this.#record.hi &&
        now[1] === this.#record.lo
      )
        __traceEnter(this.#prior);
      return;
    }
    __traceEnd(this.#record.clone(), this.#prior);
  }

  [Symbol.dispose](this: Mut<this>): void {
    this.end();
  }
}

// Begins a span under the current one, a new trace when there is none, and makes it current
// for this task and the tasks it spawns. With tracing off it records nothing.
export function span(name: string): Span {
  if (!__traceOn())
    return new Span(
      {
        name: "",
        hi: 0,
        lo: 0,
        id: 0,
        parent: 0,
        flags: 0,
        kind: 0,
        start: 0,
        end: 0,
        attributes: [],
        events: [],
        status: 0,
        message: "",
      },
      [],
      false,
    );
  const prior = __traceWords();
  return new Span(__traceBegin(name, 1, prior), prior, true);
}

// Sets where spans go, in place of what the environment says.
export function configureTracing(options: TracingOptions): void {
  __traceConfigure(
    options.endpoint,
    options.serviceName,
    options.batchDelay,
    options.exporter,
    options.sampler,
    options.samplerArg,
  );
}

// Sends the spans that have ended so far, std:log's entries and std:metrics' families, without
// waiting for their batch's timer. A program about to return awaits this, or it runs on until the
// timer has sent them.
export async function flushTraces(): Promise<void> {
  await __traceSend();
}

// The spans that ended since the last take while the exporter is "memory", in the order they
// started.
export function takeSpans(): FinishedSpan[] {
  let out: FinishedSpan[] = [];
  for (const r of __traceTake()) {
    let attributes = new Map<string, string>();
    for (const a of r.attributes) {
      const v = a.value;
      attributes.set(
        a.key.clone(),
        typeof v === "string"
          ? v.clone()
          : typeof v === "boolean"
            ? v
              ? "true"
              : "false"
            : String(v),
      );
    }
    out.push({
      name: r.name.clone(),
      kind: r.kind,
      spanId: __traceHex([r.id]),
      parentSpanId: r.parent === 0 ? "" : __traceHex([r.parent]),
      start: r.start,
      attributes: attributes,
    });
  }
  out.sort((a, b) => a.start - b.start);
  return out;
}

// The spans as a tree, a name a line, indented two spaces under its parent, siblings in the order
// they started; a span whose parent isn't among them is a root.
export function spanTree(spans: Ref<FinishedSpan[]>): string {
  let out = "";
  for (let i: usize = 0; i < spans.length; i++)
    if (!spans.some((p) => p.spanId === spans[i].parentSpanId))
      out += treeLines(spans, i, 0);
  return out;
}

function treeLines(
  spans: Ref<FinishedSpan[]>,
  at: usize,
  depth: usize,
): string {
  let out = "  ".repeat(depth) + spans[at].name + "\n";
  for (let j: usize = 0; j < spans.length; j++)
    if (spans[j].parentSpanId === spans[at].spanId)
      out += treeLines(spans, j, depth + 1);
  return out;
}

// The database queries the spans ran, as their db.query.text, in the order they started.
export function dbQueries(spans: Ref<FinishedSpan[]>): string[] {
  let out: string[] = [];
  for (const s of spans) {
    const text = s.attributes.get("db.query.text");
    if (text !== null) out.push(text.clone());
  }
  return out;
}
