// Error reports to a Sentry-compatible endpoint, as @sentry/node sends them: init({ dsn }), or
// SENTRY_DSN, turns them on, and then serve reports each handler's panic and each error a route's
// handler throws that none caught, beside what captureException and captureMessage send.
// Per-task request context carries method, route, request id, release, tags, user and bounded
// breadcrumbs of log entries, outgoing requests and queries. Headers, bodies, client addresses
// and query values are omitted by default unless explicitly opted in.

export type SeverityLevel = __SentrySeverity;
export type SentryUser = __SentryUser;
export type Breadcrumb = __SentryBreadcrumb;
export type SentryRequest = __SentryRequest;
export type SentryExceptionValue = __SentryExceptionValue;
export type SentryEvent = __SentryEvent;

export type SentryOptions = {
  dsn?: string;
  environment?: string;
  release?: string;
  maxBreadcrumbs?: i64;
  sendDefaultPii?: boolean;
  includeHeaders?: boolean;
  includeQueryValues?: boolean;
  includeRemoteAddress?: boolean;
  includeBody?: boolean;
  beforeSend?: (event: SentryEvent) => SentryEvent | null | undefined;
};

export type SentryRequestContextInput = {
  method?: string;
  url?: string;
  route?: string;
  requestId?: string;
  headers?: Record<string, string>;
  body?: string;
  remoteAddr?: string;
};

export type SentryMiddlewareOptions = {
  requestIdHeader?: string;
};

// Sets where reports go, in place of SENTRY_DSN, SENTRY_ENVIRONMENT and SENTRY_RELEASE; a dsn of
// "" turns them off. Privacy defaults omit headers, bodies, remote addresses and query values.
export function init(options: SentryOptions): void {
  __errorsConfigure(
    options.dsn,
    options.environment,
    options.release,
    options.maxBreadcrumbs,
    options.sendDefaultPii,
    options.includeHeaders,
    options.includeQueryValues,
    options.includeRemoteAddress,
    options.includeBody,
    options.beforeSend,
  );
}

// Sends an error as an exception event, its name as the type, and gives the event's id, or "" when
// reporting is off, dropped by beforeSend, or rejected by the endpoint.
export async function captureException<
  E extends { name: string; message: string },
>(err: E): Promise<string> {
  return await __errorsCapture(
    "error",
    err.name.clone(),
    err.message.clone(),
    "",
    "",
  );
}

// Sends a message as an event at level.
export async function captureMessage(
  message: string,
  level: SeverityLevel = "info",
): Promise<string> {
  return await __errorsCapture(level, "", message, "", "");
}

// Sets a single tag on the current task/request scope.
export function setTag(key: string, value: string): void {
  __errorsSetTag(key, value);
}

// Sets multiple tags on the current task/request scope.
export function setTags(tags: Record<string, string>): void {
  __errorsSetTags(tags);
}

// Sets or clears the user on the current task/request scope.
export function setUser(user: SentryUser | null): void {
  __errorsSetUser(user);
}

// Appends a breadcrumb to the current task/request scope's bounded ring buffer.
export function addBreadcrumb(breadcrumb: Breadcrumb): void {
  __errorsAddBreadcrumb(breadcrumb);
}

// Sets request metadata on the current task/request scope.
export function setRequestContext(ctx: SentryRequestContextInput): void {
  __errorsSetRequestContext(
    ctx.method,
    ctx.url,
    ctx.route,
    ctx.requestId,
    ctx.headers,
    ctx.body,
    ctx.remoteAddr,
  );
}

// Resets the current task/request scope.
export function clearScope(): void {
  __errorsClearScope();
}

// Runs a synchronous callback inside a fresh isolated Sentry scope.
export function withScope<R>(fn: () => R): R {
  const emptyHeaders: Record<string, string> = {};
  using _scope = new __ErrorsScope("", "", "", "", "", emptyHeaders);
  return fn();
}

// Runs an async callback inside a fresh isolated Sentry scope, cleaning up on completion.
export async function withScopeAsync<R>(fn: () => Promise<R>): Promise<R> {
  const emptyHeaders: Record<string, string> = {};
  using _scope = new __ErrorsScope("", "", "", "", "", emptyHeaders);
  const res = await fn();
  return res;
}

// A Router middleware wrapping each request in a fresh isolated Sentry scope with method,
// sanitized path, route and request id, cleaning up when the request finishes.
export function sentryMiddleware(
  options?: SentryMiddlewareOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const headerName =
    options !== null && options.requestIdHeader !== null
      ? options.requestIdHeader!
      : "x-request-id";
  return async (req: Request, next: (req: Request) => Promise<Response>) => {
    const given = req.headers.get(headerName);
    let reqId =
      given !== null && __logUsable(given) ? given : __logRequest();
    if (reqId.length === 0) {
      reqId = __traceHex([__traceFresh()[0]]);
    }
    let headers: Record<string, string> = {};
    if (__errorsWantsHeaders()) {
      for (const [k, v] of req.headers.entries()) {
        headers[k] = v;
      }
    }
    const reqUrl = req.url.length > 0 ? req.url.clone() : req.path.clone();
    using _scope = new __ErrorsScope(
      req.method.clone(),
      reqUrl,
      "",
      reqId,
      req.remoteAddr.clone(),
      headers,
    );
    const res = await next(req);
    return res;
  };
}
