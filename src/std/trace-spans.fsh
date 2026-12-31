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
  if (open.length > 0 && (open[0].flags & 1) !== 0)
    open[0].attributes.push({ key: key, value: value });
}

// Ends the span, failed with the message unless that is null.
function __traceDone(open: Mut<__traceOpen>, failure: string | null): void {
  const record = open.pop();
  if (record === null) return;
  if ((record.flags & 1) === 0) return;
  let done = record;
  if (failure !== null) {
    done.status = 2;
    done.message = failure;
  }
  __traceFinish(done);
}

// Strips any userinfo (user:pass@) from a URL's authority so credentials are never recorded in
// url.full. Returns the original string without allocating when there is no userinfo.
function __traceStripUserinfo(url: string): string {
  const schemeEnd = url.indexOf("://");
  if (schemeEnd < 0) return url;
  const authStart = schemeEnd + 3;
  let authEnd = url.length as i64;
  for (let i = authStart; i < authEnd; i++) {
    const c = url.charCodeAt(i as usize) as i64;
    if (c === 47 || c === 63 || c === 35) {
      authEnd = i;
      break;
    }
  }
  let at: i64 = -1;
  for (let i = authStart; i < authEnd; i++) {
    if ((url.charCodeAt(i as usize) as i64) === 64) at = i;
  }
  if (at < 0) return url;
  return url.slice(0, authStart) + url.slice(at + 1);
}

// fetch's client span, named by its method as OpenTelemetry's HTTP conventions name one.
function __traceFetch(
  method: string,
  url: string,
  host: string,
  port: i64,
): __traceOpen {
  if (!__traceOn()) return [];
  let open = __traceChild(method.clone(), 3);
  if (open.length === 0) return open;
  if ((open[0].flags & 1) !== 0) {
    __traceSet(open, "http.request.method", method);
    __traceSet(open, "url.full", __traceStripUserinfo(url));
    __traceSet(open, "server.address", host);
    __traceSet(open, "server.port", port);
  }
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

// Extracts the leading SQL verb, skipping ASCII whitespace, -- line comments, /* */ block
// comments and optional leading '(', and scanning only the ASCII identifier token.
function __traceSqlOp(sql: string, fallback: string): string {
  const n = sql.length;
  let i: usize = 0;
  while (i < n) {
    const c = sql.charCodeAt(i) as i64;
    if (c <= 32 || c === 40) {
      i++;
      continue;
    }
    if (c === 45 && i + 1 < n && (sql.charCodeAt(i + 1) as i64) === 45) {
      i += 2;
      while (i < n && (sql.charCodeAt(i) as i64) !== 10) i++;
      continue;
    }
    if (c === 47 && i + 1 < n && (sql.charCodeAt(i + 1) as i64) === 42) {
      i += 2;
      while (i + 1 < n) {
        if (
          (sql.charCodeAt(i) as i64) === 42 &&
          (sql.charCodeAt(i + 1) as i64) === 47
        ) {
          i += 2;
          break;
        }
        i++;
      }
      if (i + 1 >= n) i = n;
      continue;
    }
    break;
  }
  const start = i;
  while (i < n) {
    const c = sql.charCodeAt(i) as i64;
    if (
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c === 95
    ) {
      i++;
    } else {
      break;
    }
  }
  return i > start
    ? sql.slice(start as i64, i as i64).toUpperCase()
    : fallback.clone();
}

// A query's client span, named by its statement's leading SQL verb, as OpenTelemetry's
// database conventions name one when nothing finer is known.
function __traceQuery(system: string, sql: string): __traceOpen {
  __errorsBreadcrumbQuery(system.clone(), sql.clone());
  if (!__traceOn()) return [];
  const prior = __traceWords();
  if (prior[2] === 0 || __traceSample(prior[1], true, prior[3]) === 0)
    return [];
  const op = __traceSqlOp(sql, system);
  const record = __traceBegin(op.clone(), 3, prior);
  __traceEnter(prior);
  let open: __traceOpen = [record];
  __traceSet(open, "db.system", system);
  __traceSet(open, "db.operation.name", op);
  __traceSet(open, "db.query.text", sql);
  return open;
}

// A command-based datastore client span (such as Redis), recording only the command name and
// never its arguments or values.
function __traceCommand(system: string, command: string): __traceOpen {
  if (!__traceOn()) return [];
  const prior = __traceWords();
  if (prior[2] === 0 || __traceSample(prior[1], true, prior[3]) === 0)
    return [];
  const op = command.trim().toUpperCase();
  const name = op.length > 0 ? op.clone() : system.clone();
  const record = __traceBegin(name, 3, prior);
  __traceEnter(prior);
  let open: __traceOpen = [record];
  __traceSet(open, "db.system", system);
  __traceSet(open, "db.operation.name", op.length > 0 ? op : system);
  return open;
}

// A messaging client span (such as Kafka), recording system, operation type ("publish" or
// "receive") and destination name, never message payloads.
function __traceMessaging(
  system: string,
  operation: string,
  destination: string,
): __traceOpen {
  if (!__traceOn()) return [];
  const prior = __traceWords();
  if (prior[2] === 0 || __traceSample(prior[1], true, prior[3]) === 0)
    return [];
  const kind: i64 =
    operation === "publish" ? 4 : operation === "receive" ? 5 : 3;
  const name =
    destination.length > 0 ? operation + " " + destination : operation.clone();
  const record = __traceBegin(name, kind, prior);
  __traceEnter(prior);
  let open: __traceOpen = [record];
  __traceSet(open, "messaging.system", system);
  __traceSet(open, "messaging.operation.type", operation);
  if (destination.length > 0)
    __traceSet(open, "messaging.destination.name", destination);
  return open;
}

// Ends fetch's span with the response's status; a 4xx or 5xx is a failed request.
function __traceFetched(open: Mut<__traceOpen>, status: i64): void {
  if (open.length === 0) return;
  if ((open[0].flags & 1) === 0) {
    open.pop();
    return;
  }
  __traceSet(open, "http.response.status_code", status);
  if (status >= 400) __traceSet(open, "error.type", String(status));
  __traceDone(open, status >= 400 ? "" : null);
}
