// Error reports sent to a Sentry-compatible endpoint, in a program that imports std:sentry: the
// events the module captures, and serve's handler panics and errors no handler caught. A DSN,
// "<scheme>://<key>@<host>[/<path>]/<project>", from init or SENTRY_DSN turns reporting on; each
// event is posted as a Sentry envelope, and one that can't be delivered is dropped.
// Request context (method, route, request id, tags, user and bounded breadcrumbs of log entries,
// outgoing requests and database queries) is isolated per async task context via fsh_rt_context_*.
// Headers, request bodies, client addresses and query values are omitted by default unless opted in.

type __SentrySeverity = "fatal" | "error" | "warning" | "info" | "debug";

type __SentryUser = {
  id?: string;
  email?: string;
  username?: string;
  ip_address?: string;
};

type __SentryBreadcrumb = {
  type?: string;
  category?: string;
  message?: string;
  level?: __SentrySeverity;
  timestamp?: f64;
  data?: Record<string, string>;
};

type __SentryRequest = {
  method?: string;
  url?: string;
  query_string?: string;
  headers?: Record<string, string>;
  data?: string;
  env?: Record<string, string>;
};

type __SentryExceptionValue = {
  type: string;
  value: string;
};

type __SentryEvent = {
  event_id: string;
  timestamp: f64;
  platform: string;
  logger: string;
  level: __SentrySeverity;
  environment?: string;
  release?: string;
  transaction?: string;
  exception?: { values: __SentryExceptionValue[] };
  message?: { formatted: string };
  request?: __SentryRequest;
  tags: Record<string, string>;
  user?: __SentryUser;
  breadcrumbs: __SentryBreadcrumb[];
};

type __SentryBeforeSend = (
  event: __SentryEvent,
) => __SentryEvent | null | undefined;

type __errorsSettings = {
  read: boolean;
  url: string;
  auth: string;
  dsn: string;
  environment: string;
  release: string;
  maxBreadcrumbs: i64;
  includeHeaders: boolean;
  includeQueryValues: boolean;
  includeRemoteAddress: boolean;
  includeBody: boolean;
  beforeSend: __SentryBeforeSend[];
};

const __errorsHeld = lazy(
  () =>
    new Lock<__errorsSettings>({
      read: false,
      url: "",
      auth: "",
      dsn: "",
      environment: "",
      release: "",
      maxBreadcrumbs: 100,
      includeHeaders: false,
      includeQueryValues: false,
      includeRemoteAddress: false,
      includeBody: false,
      beforeSend: [],
    }),
);

type __errorsScopeData = {
  method: string;
  path: string;
  route: string;
  requestId: string;
  queryString: string;
  headers: Record<string, string>;
  body: string;
  remoteAddr: string;
  tags: Record<string, string>;
  user: __SentryUser | null;
  breadcrumbs: __SentryBreadcrumb[];
  crumbHead: usize;
  maxBreadcrumbs: i64;
};

type __errorsScopeBox = shared<{
  lock: Lock<__errorsScopeData>;
}>;

type __errorsScopeStore = {
  scopes: Map<i64, __errorsScopeBox>;
  globalBox: __errorsScopeBox;
  swept: i64;
};

function __errorsEmptyScopeData(maxBreadcrumbs: i64): __errorsScopeData {
  const emptyHeaders: Record<string, string> = {};
  const emptyTags: Record<string, string> = {};
  const emptyCrumbs: __SentryBreadcrumb[] = [];
  return {
    method: "",
    path: "",
    route: "",
    requestId: "",
    queryString: "",
    headers: emptyHeaders,
    body: "",
    remoteAddr: "",
    tags: emptyTags,
    user: null,
    breadcrumbs: emptyCrumbs,
    crumbHead: 0,
    maxBreadcrumbs,
  };
}

function __errorsNewScopeBox(maxBreadcrumbs: i64): __errorsScopeBox {
  return shared({
    lock: new Lock<__errorsScopeData>(__errorsEmptyScopeData(maxBreadcrumbs)),
  });
}

const __errorsScopes = lazy(
  () =>
    new Lock<__errorsScopeStore>({
      scopes: new Map<i64, __errorsScopeBox>(),
      globalBox: __errorsNewScopeBox(100),
      swept: 0,
    }),
);

// Strips fragment, query string, and any userinfo (user:pass@) from a URL or path.
// Returns the sanitized URL/path and the raw query string (without leading '?').
function __errorsStripUrl(raw: string): { cleanUrl: string; query: string } {
  const hash = raw.indexOf("#");
  const noHash = hash >= 0 ? raw.slice(0, hash) : raw.clone();
  const q = noHash.indexOf("?");
  let before = q >= 0 ? noHash.slice(0, q) : noHash;
  const query = q >= 0 ? noHash.slice(q + 1) : "";
  const scheme = before.indexOf("://");
  if (scheme >= 0) {
    const afterScheme = scheme + 3;
    const slash = before.indexOf("/", afterScheme);
    const authorityEnd = slash >= 0 ? slash : (before.length as i64);
    const at = before.indexOf("@", afterScheme);
    if (at >= 0 && at < authorityEnd) {
      before = before.slice(0, afterScheme) + before.slice(at + 1);
    }
  }
  return { cleanUrl: before, query };
}

// Extracts only the path portion from a full URL or path string (without query or fragment).
function __errorsPathOnly(raw: string): string {
  const stripped = __errorsStripUrl(raw).cleanUrl;
  const scheme = stripped.indexOf("://");
  if (scheme >= 0) {
    const slash = stripped.indexOf("/", scheme + 3);
    if (slash >= 0) return stripped.slice(slash);
    return "/";
  }
  return stripped;
}

// Replaces single-quoted SQL string literals with '?' and collapses whitespace so query
// breadcrumbs keep the operation and structure without leaking inline values.
function __errorsSanitizeSql(sql: string): string {
  let out = "";
  let i: usize = 0;
  let inSpace = true;
  const n = sql.length;
  while (i < n) {
    const c = sql.charCodeAt(i) as i64;
    if (c === 39) {
      // Single-quoted literal
      if (!inSpace && out.length > 0 && out.charCodeAt(out.length - 1) === 32) {
        // already spaced
      }
      out += "'?'";
      inSpace = false;
      i++;
      while (i < n) {
        if ((sql.charCodeAt(i) as i64) === 39) {
          if (i + 1 < n && (sql.charCodeAt(i + 1) as i64) === 39) {
            i += 2;
            continue;
          }
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (c === 32 || c === 9 || c === 10 || c === 13) {
      if (!inSpace) {
        out += " ";
        inSpace = true;
      }
      i++;
      continue;
    }
    out += sql.charAt(i as i64);
    inSpace = false;
    i++;
    if (out.length >= 512) {
      return out.trim() + "...";
    }
  }
  return out.trim();
}

// The envelope URL and auth header a DSN gives, or null for one that isn't a Sentry DSN.
function __errorsTarget(dsn: string): string[] | null {
  const m = dsn.match(
    /^(https?):\/\/([^@\/]+)@([^\/?#]+)((?:\/[^\/?#]+)*)\/([^\/?#]+)\/?$/,
  );
  if (m === null) return null;
  return [
    m[1] + "://" + m[3] + m[4] + "/api/" + m[5] + "/envelope/",
    "Sentry sentry_version=7, sentry_key=" + m[2] + ", sentry_client=fish/1",
  ];
}

// Takes the settings; an empty DSN turns reporting off. environment and release, when given, go
// on every event, from SENTRY_ENVIRONMENT and SENTRY_RELEASE when not.
function __errorsConfigure(
  dsn: string | null,
  environment: string | null,
  release: string | null,
  maxBreadcrumbs: i64 | null,
  sendDefaultPii: boolean | null,
  includeHeaders: boolean | null,
  includeQueryValues: boolean | null,
  includeRemoteAddress: boolean | null,
  includeBody: boolean | null,
  beforeSend: __SentryBeforeSend | null,
): void {
  const given = dsn ?? __traceEnv("SENTRY_DSN");
  const target = given.length > 0 ? __errorsTarget(given) : null;
  if (given.length > 0 && target === null)
    console.error(
      "error reporting is off: '" +
        given +
        "' isn't a Sentry DSN like 'https://<key>@<host>/<project>'",
    );
  const pii = sendDefaultPii === true;
  const maxCrumbs: i64 =
    maxBreadcrumbs !== null
      ? maxBreadcrumbs! < 0
        ? 0
        : maxBreadcrumbs!
      : 100;
  const incHeaders = includeHeaders !== null ? includeHeaders! : pii;
  const incQuery = includeQueryValues !== null ? includeQueryValues! : pii;
  const incAddr = includeRemoteAddress !== null ? includeRemoteAddress! : pii;
  const incBody = includeBody !== null ? includeBody! : pii;
  let hooks: __SentryBeforeSend[] = [];
  if (beforeSend !== null) hooks.push(beforeSend!);
  __errorsHeld.update((s) => {
    s.read = true;
    s.url = target === null ? "" : target[0];
    s.auth = target === null ? "" : target[1];
    s.dsn = target === null ? "" : given;
    s.environment = environment ?? __traceEnv("SENTRY_ENVIRONMENT");
    s.release = release ?? __traceEnv("SENTRY_RELEASE");
    s.maxBreadcrumbs = maxCrumbs;
    s.includeHeaders = incHeaders;
    s.includeQueryValues = incQuery;
    s.includeRemoteAddress = incAddr;
    s.includeBody = incBody;
    s.beforeSend = hooks;
  });
  const globalBox = __errorsScopes.update((st) => st.globalBox.clone());
  globalBox.lock.update((sc) => {
    sc.maxBreadcrumbs = maxCrumbs;
    if ((sc.breadcrumbs.length as i64) > maxCrumbs) {
      let ordered = __errorsReadCrumbs(sc);
      if (maxCrumbs <= 0) {
        sc.breadcrumbs = [];
      } else {
        const drop = (ordered.length as i64) - maxCrumbs;
        sc.breadcrumbs = ordered.slice(drop);
      }
      sc.crumbHead = 0;
    }
  });
}

function __errorsSettingsNow(): __errorsSettings {
  const read = __errorsHeld.update((s): boolean => s.read);
  if (!read) {
    __errorsConfigure(
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
      null,
    );
  }
  return __errorsHeld.update((s) => ({
    read: s.read,
    url: s.url.clone(),
    auth: s.auth.clone(),
    dsn: s.dsn.clone(),
    environment: s.environment.clone(),
    release: s.release.clone(),
    maxBreadcrumbs: s.maxBreadcrumbs,
    includeHeaders: s.includeHeaders,
    includeQueryValues: s.includeQueryValues,
    includeRemoteAddress: s.includeRemoteAddress,
    includeBody: s.includeBody,
    beforeSend: s.beforeSend.map((f) => f.clone()),
  }));
}

function __errorsWantsHeaders(): boolean {
  return __errorsHeld.update((s): boolean => s.includeHeaders);
}

function __errorsMaxBreadcrumbs(): i64 {
  return __errorsHeld.update((s): i64 => s.maxBreadcrumbs);
}

function __errorsActiveBox(): __errorsScopeBox {
  let id = unsafe { fsh_rt_context_get() };
  return __errorsScopes.update((st): __errorsScopeBox => {
    while (id !== 0) {
      const found = st.scopes.get(id);
      if (found !== null) return found.clone();
      id = unsafe { fsh_rt_context_parent(id) };
    }
    return st.globalBox.clone();
  });
}

function __errorsHasTaskScope(): boolean {
  let id = unsafe { fsh_rt_context_get() };
  if (id === 0) return false;
  return __errorsScopes.update((st): boolean => {
    while (id !== 0) {
      if (st.scopes.has(id)) return true;
      id = unsafe { fsh_rt_context_parent(id) };
    }
    return false;
  });
}

function __errorsPushCrumb(
  sc: Mut<__errorsScopeData>,
  crumb: __SentryBreadcrumb,
): void {
  const cap = sc.maxBreadcrumbs;
  if (cap <= 0) return;
  let entry = crumb;
  if (entry.timestamp === null) {
    entry.timestamp = (Date.now() as f64) / 1000.0;
  }
  if ((sc.breadcrumbs.length as i64) < cap) {
    sc.breadcrumbs.push(entry);
  } else {
    const idx = sc.crumbHead % (cap as usize);
    sc.breadcrumbs[idx] = entry;
    sc.crumbHead = (idx + 1) % (cap as usize);
  }
}

function __errorsReadCrumbs(sc: Ref<__errorsScopeData>): __SentryBreadcrumb[] {
  let out: __SentryBreadcrumb[] = [];
  const n = sc.breadcrumbs.length;
  if (n === 0) return out;
  const start = sc.crumbHead % n;
  for (let i: usize = 0; i < n; i++) {
    out.push(sc.breadcrumbs[(start + i) % n].clone());
  }
  return out;
}

function __errorsSetTag(key: string, value: string): void {
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    sc.tags[key] = value;
  });
}

function __errorsSetTags(tags: Record<string, string>): void {
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    for (const k of Object.keys(tags)) {
      const v = tags[k];
      if (v !== null) sc.tags[k] = v.clone();
    }
  });
}

function __errorsSetUser(user: __SentryUser | null): void {
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    sc.user = user;
  });
}

function __errorsAddBreadcrumb(crumb: __SentryBreadcrumb): void {
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    __errorsPushCrumb(sc, crumb);
  });
}

function __errorsSetRequestContext(
  method: string | null,
  url: string | null,
  route: string | null,
  requestId: string | null,
  headers: Record<string, string> | null,
  body: string | null,
  remoteAddr: string | null,
): void {
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    if (method !== null) sc.method = method!;
    if (url !== null) {
      const stripped = __errorsStripUrl(url!);
      sc.path = __errorsPathOnly(stripped.cleanUrl);
      sc.queryString = stripped.query;
    }
    if (route !== null) sc.route = route!;
    if (requestId !== null) sc.requestId = requestId!;
    if (headers !== null) sc.headers = headers!;
    if (body !== null) sc.body = body!;
    if (remoteAddr !== null) sc.remoteAddr = remoteAddr!;
  });
}

function __errorsClearScope(): void {
  const maxCrumbs = __errorsMaxBreadcrumbs();
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    sc.method = "";
    sc.path = "";
    sc.route = "";
    sc.requestId = "";
    sc.queryString = "";
    sc.headers = {};
    sc.body = "";
    sc.remoteAddr = "";
    sc.tags = {};
    sc.user = null;
    sc.breadcrumbs = [];
    sc.crumbHead = 0;
    sc.maxBreadcrumbs = maxCrumbs;
  });
}

function __errorsSweepLocked(st: Mut<__errorsScopeStore>, id: i64): void {
  const live = unsafe { fsh_rt_context_live(id) } !== 0;
  if (!live) st.scopes.delete(id);
  if ((st.scopes.size as i64) <= st.swept * 2 + 8) return;
  let dead: i64[] = [];
  for (const k of st.scopes.keys()) {
    if (unsafe { fsh_rt_context_live(k) } === 0) dead.push(k);
  }
  for (const k of dead) st.scopes.delete(k);
  st.swept = st.scopes.size as i64;
}

// A disposable task-local Sentry scope for withScope, withScopeAsync, and sentryMiddleware.
class __ErrorsScope {
  private saved: i64;
  private id: i64;

  constructor(
    method: string,
    url: string,
    route: string,
    requestId: string,
    remoteAddr: string,
    headers: Record<string, string>,
  ) {
    this.saved = unsafe { fsh_rt_context_get() };
    this.id = unsafe { fsh_rt_context_enter() };
    const id = this.id;
    const maxCrumbs = __errorsMaxBreadcrumbs();
    const box = __errorsNewScopeBox(maxCrumbs);
    const stripped = __errorsStripUrl(url);
    const path = url.length > 0 ? __errorsPathOnly(stripped.cleanUrl) : "";
    box.lock.update((sc) => {
      sc.method = method;
      sc.path = path;
      sc.route = route;
      sc.requestId = requestId;
      sc.queryString = stripped.query;
      sc.remoteAddr = remoteAddr;
      sc.headers = headers;
    });
    __errorsScopes.update((st) => {
      st.scopes.set(id, box);
    });
  }

  [Symbol.dispose](): void {
    unsafe {
      fsh_rt_context_leave(this.saved);
    }
    const id = this.id;
    __errorsScopes.update((st) => {
      __errorsSweepLocked(st, id);
    });
  }
}

// Hooks called by Http1 / Http2 when spawning a request handler task.
function __errorsBeginRequest(
  method: string,
  url: string,
  remoteAddr: string,
  headers: Record<string, string>,
): i64[] {
  const saved = unsafe { fsh_rt_context_get() };
  const id = unsafe { fsh_rt_context_enter() };
  const maxCrumbs = __errorsMaxBreadcrumbs();
  const box = __errorsNewScopeBox(maxCrumbs);
  const stripped = __errorsStripUrl(url);
  const path = url.length > 0 ? __errorsPathOnly(stripped.cleanUrl) : "";
  box.lock.update((sc) => {
    sc.method = method;
    sc.path = path;
    sc.queryString = stripped.query;
    sc.remoteAddr = remoteAddr;
    sc.headers = headers;
  });
  __errorsScopes.update((st) => {
    st.scopes.set(id, box);
  });
  return [saved, id];
}

function __errorsDetachRequest(handle: Ref<i64[]>): void {
  if (handle.length < 2) return;
  unsafe {
    fsh_rt_context_leave(handle[0]);
  }
}

function __errorsEndRequest(handle: Ref<i64[]>): void {
  if (handle.length < 2) return;
  const id = handle[1];
  __errorsScopes.update((st) => {
    __errorsSweepLocked(st, id);
  });
}

function __errorsSetRequestId(id: string): void {
  if (!__errorsHasTaskScope()) return;
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    sc.requestId = id;
  });
}

function __errorsSetRoute(route: string): void {
  if (!__errorsHasTaskScope()) return;
  const box = __errorsActiveBox();
  box.lock.update((sc) => {
    sc.route = route;
  });
}

// Automatic breadcrumb hooks for std:log, fetch, and DB drivers.
function __errorsBreadcrumbLog(
  level: i64,
  module: string,
  message: string,
): void {
  if (!__errorsHasTaskScope()) return;
  const sev: __SentrySeverity =
    level === 0
      ? "debug"
      : level === 1
        ? "info"
        : level === 2
          ? "warning"
          : "error";
  const category = module.length > 0 ? "log." + module : "log";
  __errorsAddBreadcrumb({
    type: "default",
    category,
    message,
    level: sev,
  });
}

function __errorsBreadcrumbHttp(
  method: string,
  url: string,
  status: i64,
  error: string,
): void {
  if (!__errorsHasTaskScope()) return;
  const sentryUrl = __errorsHeld.update((s): string => s.url.clone());
  if (sentryUrl.length > 0 && url === sentryUrl) return;
  const cleanUrl = __errorsStripUrl(url).cleanUrl;
  let data: Record<string, string> = {};
  data["method"] = method.clone();
  data["url"] = cleanUrl.clone();
  if (status > 0) data["status_code"] = String(status);
  if (error.length > 0) data["error"] = error;
  const sev: __SentrySeverity =
    error.length > 0 || status >= 500
      ? "error"
      : status >= 400
        ? "warning"
        : "info";
  __errorsAddBreadcrumb({
    type: "http",
    category: "http",
    message: method + " " + cleanUrl,
    level: sev,
    data,
  });
}

function __errorsBreadcrumbQuery(system: string, sql: string): void {
  if (!__errorsHasTaskScope()) return;
  const sanitized = __errorsSanitizeSql(sql);
  let data: Record<string, string> = {};
  data["db.system"] = system.clone();
  __errorsAddBreadcrumb({
    type: "query",
    category: "db." + system,
    message: sanitized,
    level: "info",
    data,
  });
}

type __errorsSnapshot = {
  method: string;
  path: string;
  route: string;
  requestId: string;
  queryString: string;
  headers: Record<string, string>;
  body: string;
  remoteAddr: string;
  tags: Record<string, string>;
  user: __SentryUser | null;
  breadcrumbs: __SentryBreadcrumb[];
};

function __errorsSnapshotBox(
  taskBox: __errorsScopeBox | null,
  globalBox: __errorsScopeBox,
): __errorsSnapshot {
  let tags: Record<string, string> = {};
  let user: __SentryUser | null = null;
  let method = "";
  let path = "";
  let route = "";
  let requestId = "";
  let queryString = "";
  let headers: Record<string, string> = {};
  let body = "";
  let remoteAddr = "";
  let breadcrumbs: __SentryBreadcrumb[] = [];

  globalBox.lock.update((g) => {
    for (const k of Object.keys(g.tags)) {
      const v = g.tags[k];
      if (v !== null) tags[k] = v.clone();
    }
    if (g.user !== null) user = g.user.clone();
    if (taskBox === null) {
      method = g.method.clone();
      path = g.path.clone();
      route = g.route.clone();
      requestId = g.requestId.clone();
      queryString = g.queryString.clone();
      headers = g.headers.clone();
      body = g.body.clone();
      remoteAddr = g.remoteAddr.clone();
      breadcrumbs = __errorsReadCrumbs(g);
    }
  });

  if (taskBox !== null) {
    const tb = taskBox!;
    tb.lock.update((sc) => {
      method = sc.method.clone();
      path = sc.path.clone();
      route = sc.route.clone();
      requestId = sc.requestId.clone();
      queryString = sc.queryString.clone();
      headers = sc.headers.clone();
      body = sc.body.clone();
      remoteAddr = sc.remoteAddr.clone();
      for (const k of Object.keys(sc.tags)) {
        const v = sc.tags[k];
        if (v !== null) tags[k] = v.clone();
      }
      if (sc.user !== null) user = sc.user.clone();
      breadcrumbs = __errorsReadCrumbs(sc);
    });
  }

  if (requestId.length === 0) {
    requestId = __logRequest();
  }

  return {
    method,
    path,
    route,
    requestId,
    queryString,
    headers,
    body,
    remoteAddr,
    tags,
    user,
    breadcrumbs,
  };
}

function __errorsSnapshotCurrent(): __errorsSnapshot {
  let id = unsafe { fsh_rt_context_get() };
  const boxes = __errorsScopes.update(
    (
      st,
    ): {
      taskBox: __errorsScopeBox | null;
      globalBox: __errorsScopeBox;
    } => {
      let found: __errorsScopeBox | null = null;
      while (id !== 0) {
        const b = st.scopes.get(id);
        if (b !== null) {
          found = b.clone();
          break;
        }
        id = unsafe { fsh_rt_context_parent(id) };
      }
      return { taskBox: found, globalBox: st.globalBox.clone() };
    },
  );
  return __errorsSnapshotBox(boxes.taskBox, boxes.globalBox);
}

function __errorsSnapshotById(ctxId: i64): __errorsSnapshot {
  const boxes = __errorsScopes.update(
    (
      st,
    ): {
      taskBox: __errorsScopeBox | null;
      globalBox: __errorsScopeBox;
    } => {
      let id = ctxId;
      let found: __errorsScopeBox | null = null;
      while (id !== 0) {
        const b = st.scopes.get(id);
        if (b !== null) {
          found = b.clone();
          break;
        }
        id = unsafe { fsh_rt_context_parent(id) };
      }
      return { taskBox: found, globalBox: st.globalBox.clone() };
    },
  );
  return __errorsSnapshotBox(boxes.taskBox, boxes.globalBox);
}

function __errorsBuildEvent(
  id: string,
  s: Ref<__errorsSettings>,
  snap: __errorsSnapshot,
  level: __SentrySeverity,
  type: string,
  value: string,
  fallbackMethod: string,
  fallbackPath: string,
): __SentryEvent {
  const method = snap.method.length > 0 ? snap.method : fallbackMethod;
  const rawPath = snap.path.length > 0 ? snap.path : fallbackPath;
  const strippedFallback = __errorsStripUrl(rawPath);
  const cleanPath =
    rawPath.length > 0 ? __errorsPathOnly(strippedFallback.cleanUrl) : "";
  const query =
    snap.queryString.length > 0 ? snap.queryString : strippedFallback.query;

  let tags = snap.tags;
  if (snap.requestId.length > 0 && tags["request_id"] === undefined) {
    tags["request_id"] = snap.requestId;
  }
  if (snap.route.length > 0 && tags["route"] === undefined) {
    tags["route"] = snap.route.clone();
  }

  let reqObj: __SentryRequest | undefined = undefined;
  if (method.length > 0 || cleanPath.length > 0) {
    const reqUrl =
      s.includeQueryValues && query.length > 0
        ? cleanPath + "?" + query
        : cleanPath;
    let builtReq: __SentryRequest = {};
    if (method.length > 0) builtReq.method = method.clone();
    if (reqUrl.length > 0) builtReq.url = reqUrl;
    if (s.includeQueryValues && query.length > 0) {
      builtReq.query_string = query;
    }
    if (s.includeHeaders && Object.keys(snap.headers).length > 0) {
      builtReq.headers = snap.headers;
    }
    if (s.includeBody && snap.body.length > 0) {
      builtReq.data = snap.body;
    }
    if (s.includeRemoteAddress && snap.remoteAddr.length > 0) {
      let envObj: Record<string, string> = {};
      envObj["REMOTE_ADDR"] = snap.remoteAddr;
      builtReq.env = envObj;
    }
    reqObj = builtReq;
  }

  let ev: __SentryEvent = {
    event_id: id,
    timestamp: (Date.now() as f64) / 1000.0,
    platform: "other",
    logger: "fish",
    level,
    tags,
    breadcrumbs: snap.breadcrumbs,
  };
  if (s.environment.length > 0) ev.environment = s.environment.clone();
  if (s.release.length > 0) ev.release = s.release.clone();
  if (snap.route.length > 0) {
    ev.transaction =
      method.length > 0 ? method + " " + snap.route : snap.route;
  }
  if (type.length > 0) {
    ev.exception = { values: [{ type, value }] };
  } else {
    ev.message = { formatted: value };
  }
  if (reqObj !== undefined) ev.request = reqObj;
  if (snap.user !== null) ev.user = snap.user!;
  return ev;
}

function __errorsSerializeRecord(rec: Ref<Record<string, string>>): string {
  const keys = Object.keys(rec);
  let out = "{";
  for (let i: usize = 0; i < keys.length; i++) {
    if (i > 0) out += ",";
    const k = keys[i];
    const v = rec[k];
    out += JSON.stringify(k) + ":" + JSON.stringify(v ?? "");
  }
  return out + "}";
}

function __errorsSerializeBreadcrumb(b: Ref<__SentryBreadcrumb>): string {
  let out = "{";
  let first = true;
  if (b.type !== null && b.type!.length > 0) {
    out += '"type":' + JSON.stringify(b.type!);
    first = false;
  }
  if (b.category !== null && b.category!.length > 0) {
    if (!first) out += ",";
    out += '"category":' + JSON.stringify(b.category!);
    first = false;
  }
  if (b.message !== null && b.message!.length > 0) {
    if (!first) out += ",";
    out += '"message":' + JSON.stringify(b.message!);
    first = false;
  }
  if (b.level !== null) {
    if (!first) out += ",";
    out += '"level":' + JSON.stringify(b.level!);
    first = false;
  }
  if (b.timestamp !== null) {
    if (!first) out += ",";
    out += '"timestamp":' + String(b.timestamp!);
    first = false;
  }
  if (b.data !== null && Object.keys(b.data!).length > 0) {
    if (!first) out += ",";
    out += '"data":' + __errorsSerializeRecord(b.data!);
  }
  return out + "}";
}

function __errorsSerializeRequest(r: Ref<__SentryRequest>): string {
  let out = "{";
  let first = true;
  if (r.method !== null && r.method!.length > 0) {
    out += '"method":' + JSON.stringify(r.method!);
    first = false;
  }
  if (r.url !== null && r.url!.length > 0) {
    if (!first) out += ",";
    out += '"url":' + JSON.stringify(r.url!);
    first = false;
  }
  if (r.query_string !== null && r.query_string!.length > 0) {
    if (!first) out += ",";
    out += '"query_string":' + JSON.stringify(r.query_string!);
    first = false;
  }
  if (r.headers !== null && Object.keys(r.headers!).length > 0) {
    if (!first) out += ",";
    out += '"headers":' + __errorsSerializeRecord(r.headers!);
    first = false;
  }
  if (r.data !== null && r.data!.length > 0) {
    if (!first) out += ",";
    out += '"data":' + JSON.stringify(r.data!);
    first = false;
  }
  if (r.env !== null && Object.keys(r.env!).length > 0) {
    if (!first) out += ",";
    out += '"env":' + __errorsSerializeRecord(r.env!);
  }
  return out + "}";
}

function __errorsSerializeUser(u: Ref<__SentryUser>): string {
  let out = "{";
  let first = true;
  if (u.id !== null && u.id!.length > 0) {
    out += '"id":' + JSON.stringify(u.id!);
    first = false;
  }
  if (u.email !== null && u.email!.length > 0) {
    if (!first) out += ",";
    out += '"email":' + JSON.stringify(u.email!);
    first = false;
  }
  if (u.username !== null && u.username!.length > 0) {
    if (!first) out += ",";
    out += '"username":' + JSON.stringify(u.username!);
    first = false;
  }
  if (u.ip_address !== null && u.ip_address!.length > 0) {
    if (!first) out += ",";
    out += '"ip_address":' + JSON.stringify(u.ip_address!);
  }
  return out + "}";
}

function __errorsSerializeEvent(ev: Ref<__SentryEvent>): string {
  let out =
    '{"event_id":' +
    JSON.stringify(ev.event_id) +
    ',"timestamp":' +
    String(ev.timestamp) +
    ',"platform":' +
    JSON.stringify(ev.platform) +
    ',"logger":' +
    JSON.stringify(ev.logger) +
    ',"level":' +
    JSON.stringify(ev.level);
  if (ev.environment !== null && ev.environment!.length > 0) {
    out += ',"environment":' + JSON.stringify(ev.environment!);
  }
  if (ev.release !== null && ev.release!.length > 0) {
    out += ',"release":' + JSON.stringify(ev.release!);
  }
  if (ev.transaction !== null && ev.transaction!.length > 0) {
    out += ',"transaction":' + JSON.stringify(ev.transaction!);
  }
  if (ev.exception !== null && ev.exception!.values.length > 0) {
    out += ',"exception":{"values":[';
    for (let i: usize = 0; i < ev.exception!.values.length; i++) {
      if (i > 0) out += ",";
      const v = ev.exception!.values[i].clone();
      out +=
        '{"type":' +
        JSON.stringify(v.type) +
        ',"value":' +
        JSON.stringify(v.value) +
        "}";
    }
    out += "]}";
  } else if (ev.message !== null) {
    out +=
      ',"message":{"formatted":' + JSON.stringify(ev.message!.formatted) + "}";
  }
  if (ev.request !== null) {
    const reqJson = __errorsSerializeRequest(ev.request!);
    if (reqJson.length > 2) out += ',"request":' + reqJson;
  }
  if (Object.keys(ev.tags).length > 0) {
    out += ',"tags":' + __errorsSerializeRecord(ev.tags);
  }
  if (ev.user !== null) {
    const userJson = __errorsSerializeUser(ev.user!);
    if (userJson.length > 2) out += ',"user":' + userJson;
  }
  if (ev.breadcrumbs.length > 0) {
    out += ',"breadcrumbs":{"values":[';
    for (let i: usize = 0; i < ev.breadcrumbs.length; i++) {
      if (i > 0) out += ",";
      out += __errorsSerializeBreadcrumb(ev.breadcrumbs[i]);
    }
    out += "]}";
  }
  return out + "}";
}

// Sends a pre-snapshotted event, running beforeSend if configured.
async function __errorsSendSnapshot(
  snap: __errorsSnapshot,
  level: __SentrySeverity,
  type: string,
  value: string,
  fallbackMethod: string,
  fallbackPath: string,
): Promise<string> {
  const s = __errorsSettingsNow();
  if (s.url.length === 0) return "";
  const id = __traceHex(__traceFresh().slice(0, 2));
  let ev = __errorsBuildEvent(
    id.clone(),
    s,
    snap,
    level,
    type,
    value,
    fallbackMethod,
    fallbackPath,
  );
  if (s.beforeSend.length > 0) {
    const hook = s.beforeSend[0].clone();
    const result = hook(ev);
    if (result === null || result === undefined) return "";
    ev = result!;
  }
  const eventJson = __errorsSerializeEvent(ev);
  const body =
    '{"event_id":"' +
    ev.event_id +
    '","sent_at":' +
    JSON.stringify(new Date().toISOString()) +
    ',"dsn":' +
    JSON.stringify(s.dsn) +
    '}\n{"type":"event"}\n' +
    eventJson +
    "\n";
  let headers = new Headers();
  headers.set("content-type", "application/x-sentry-envelope");
  headers.set("x-sentry-auth", s.auth);
  try {
    const res = await fetch(s.url, {
      method: "POST",
      headers,
      body,
      signal: AbortSignal.timeout(10000),
    });
    await res.text();
    return res.ok ? ev.event_id : "";
  } catch (_e) {
    return "";
  }
}

// Sends an event, giving its id, or "" when reporting is off, dropped by beforeSend, or rejected.
async function __errorsCapture(
  level: __SentrySeverity,
  type: string,
  value: string,
  method: string,
  path: string,
): Promise<string> {
  const snap = __errorsSnapshotCurrent();
  return await __errorsSendSnapshot(snap, level, type, value, method, path);
}

// A handler's panic, reported while serve answers 500.
function __errorsPanicked(message: string, method: string, path: string): void {
  const snap = __errorsSnapshotCurrent();
  setTimeout(async () => {
    await __errorsSendSnapshot(
      snap.clone(),
      "fatal",
      "TaskPanic",
      message.clone(),
      method.clone(),
      path.clone(),
    );
  }, 0);
}

// A handler's panic from a request whose scope was created before spawning Http1.handle.
function __errorsPanickedIn(
  handle: Ref<i64[]>,
  message: string,
  method: string,
  path: string,
): void {
  const snap =
    handle.length >= 2
      ? __errorsSnapshotById(handle[1])
      : __errorsSnapshotCurrent();
  if (handle.length >= 2) {
    const id = handle[1];
    __errorsScopes.update((st) => {
      st.scopes.delete(id);
    });
  }
  setTimeout(async () => {
    await __errorsSendSnapshot(
      snap.clone(),
      "fatal",
      "TaskPanic",
      message.clone(),
      method.clone(),
      path.clone(),
    );
  }, 0);
}

// An error a route's handler threw and no handler caught, answered with a 500.
function __errorsThrown(message: string): void {
  const snap = __errorsSnapshotCurrent();
  setTimeout(async () => {
    await __errorsSendSnapshot(
      snap.clone(),
      "error",
      "Error",
      message.clone(),
      "",
      "",
    );
  }, 0);
}
