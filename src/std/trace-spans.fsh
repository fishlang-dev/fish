// A span a hook opened, while it is open: empty when none was.
type __traceOpen = __traceRecord[];

// Opens a span of the kind under the current span, or none when there is no current span: work
// outside a trace starts none. The current span stays current: what the span covers opens none of
// its own.
function __traceChild(name: string, kind: i64): __traceOpen {
  if (!__traceOn()) return [];
  const prior = __traceWords();
  if (prior[2] === 0) return [];
  const record = __traceBegin(name, kind, prior);
  __traceEnter(prior);
  return [record];
}

function __traceSet(
  open: Mut<__traceOpen>,
  key: string,
  value: string | i64 | boolean,
): void {
  if (open.length > 0) open[0].attributes.push({ key: key, value: value });
}

// Ends the span, failed with the message unless that is null.
function __traceDone(open: Mut<__traceOpen>, failure: string | null): void {
  const record = open.pop();
  if (record === null) return;
  let done = record;
  if (failure !== null) {
    done.status = 2;
    done.message = failure;
  }
  __traceFinish(done);
}

// fetch's client span, named by its method as OpenTelemetry's HTTP conventions name one.
function __traceFetch(
  method: string,
  url: string,
  host: string,
  port: i64,
): __traceOpen {
  let open = __traceChild(method.clone(), 3);
  __traceSet(open, "http.request.method", method);
  __traceSet(open, "url.full", url);
  __traceSet(open, "server.address", host);
  __traceSet(open, "server.port", port);
  return open;
}

// The traceparent header naming the span, so the server called continues its trace, or "".
function __traceHeader(open: Ref<__traceOpen>): string {
  if (open.length === 0) return "";
  const r: Ref<__traceRecord> = open[0];
  return (
    "00-" +
    __traceHex([r.hi, r.lo]) +
    "-" +
    __traceHex([r.id]) +
    "-0" +
    String(r.flags & 1)
  );
}

// A query's client span, named by its statement's first word, the operation, as OpenTelemetry's
// database conventions name one when nothing finer is known.
function __traceQuery(system: string, sql: string): __traceOpen {
  if (!__traceOn()) return [];
  const text = sql.trim();
  let end: usize = 0;
  while (end < text.length && (text.charCodeAt(end) as i64) > 32) end++;
  let open = __traceChild(
    end > 0 ? text.slice(0, end as i64).toUpperCase() : system.clone(),
    3,
  );
  __traceSet(open, "db.system", system);
  __traceSet(open, "db.query.text", sql);
  return open;
}

// Ends fetch's span with the response's status; a 4xx or 5xx is a failed request.
function __traceFetched(open: Mut<__traceOpen>, status: i64): void {
  __traceSet(open, "http.response.status_code", status);
  if (status >= 400) __traceSet(open, "error.type", String(status));
  __traceDone(open, status >= 400 ? "" : null);
}
