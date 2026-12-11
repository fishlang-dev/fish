// Error reports sent to a Sentry-compatible endpoint, in a program that imports std:sentry: the
// events the module captures, and serve's handler panics and errors no handler caught. A DSN,
// "<scheme>://<key>@<host>[/<path>]/<project>", from init or SENTRY_DSN turns reporting on; each
// event is posted as a Sentry envelope, and one that can't be delivered is dropped.
type __errorsSettings = {
  read: boolean;
  url: string;
  auth: string;
  dsn: string;
  environment: string;
  release: string;
};
const __errorsHeld = new Lock<__errorsSettings>({
  read: false,
  url: "",
  auth: "",
  dsn: "",
  environment: "",
  release: "",
});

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
): void {
  const given = dsn ?? __traceEnv("SENTRY_DSN");
  const target = given.length > 0 ? __errorsTarget(given) : null;
  if (given.length > 0 && target === null)
    console.error(
      "error reporting is off: '" +
        given +
        "' isn't a Sentry DSN like 'https://<key>@<host>/<project>'",
    );
  __errorsHeld.update((s) => {
    s.read = true;
    s.url = target === null ? "" : target[0];
    s.auth = target === null ? "" : target[1];
    s.dsn = target === null ? "" : given;
    s.environment = environment ?? __traceEnv("SENTRY_ENVIRONMENT");
    s.release = release ?? __traceEnv("SENTRY_RELEASE");
  });
}

function __errorsSettingsNow(): __errorsSettings {
  const read = __errorsHeld.update((s): boolean => s.read);
  if (!read) __errorsConfigure(null, null, null);
  return __errorsHeld.update((s) => s.clone());
}

// One event's JSON: an exception when type isn't "", else a message, at level, with the request
// it happened in when method isn't "", and the request ID serve gave it.
function __errorsEvent(
  id: string,
  s: Ref<__errorsSettings>,
  level: string,
  type: string,
  value: string,
  method: string,
  path: string,
): string {
  let out =
    '{"event_id":"' +
    id +
    '","timestamp":' +
    String(Date.now() / 1000) +
    ',"platform":"other","logger":"fish","level":' +
    JSON.stringify(level);
  if (s.environment.length > 0)
    out += ',"environment":' + JSON.stringify(s.environment);
  if (s.release.length > 0) out += ',"release":' + JSON.stringify(s.release);
  if (type.length > 0)
    out +=
      ',"exception":{"values":[{"type":' +
      JSON.stringify(type) +
      ',"value":' +
      JSON.stringify(value) +
      "}]}";
  else out += ',"message":{"formatted":' + JSON.stringify(value) + "}";
  if (method.length > 0)
    out +=
      ',"request":{"method":' +
      JSON.stringify(method) +
      ',"url":' +
      JSON.stringify(path) +
      "}";
  const request = __logRequest();
  if (request.length > 0)
    out += ',"tags":{"request_id":' + JSON.stringify(request) + "}";
  return out + "}";
}

// Sends an event, giving its id, or "" when reporting is off or the endpoint didn't take it.
async function __errorsCapture(
  level: string,
  type: string,
  value: string,
  method: string,
  path: string,
): Promise<string> {
  const s = __errorsSettingsNow();
  if (s.url.length === 0) return "";
  const id = __traceHex(__traceFresh().slice(0, 2));
  const event = __errorsEvent(id, s, level, type, value, method, path);
  const body =
    '{"event_id":"' +
    id +
    '","sent_at":' +
    JSON.stringify(new Date().toISOString()) +
    ',"dsn":' +
    JSON.stringify(s.dsn) +
    '}\n{"type":"event"}\n' +
    event +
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
    return res.ok ? id : "";
  } catch (_e) {
    return "";
  }
}

// A handler's panic, reported while serve answers 500.
function __errorsPanicked(message: string, method: string, path: string): void {
  // A timer's callback, since serve's and the router's hooks that call this aren't async.
  setTimeout(async () => {
    await __errorsCapture(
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
  setTimeout(async () => {
    await __errorsCapture("error", "Error", message.clone(), "", "");
  }, 0);
}
