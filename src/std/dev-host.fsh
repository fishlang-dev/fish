declare function fishdev_host_start(control: Ptr<u8>): i64;
declare function fishdev_host_port(): i64;
declare function fishdev_host_hostname(): Ptr<u8>;
declare function fishdev_host_call(request: Ptr<u8>): Ptr<u8>;
declare function fishdev_host_free(text: Ptr<u8>): void;
declare function fishdev_host_page(): Ptr<u8>;
declare function fishdev_host_state(): Ptr<u8>;
type __DevReply = { status: i64; headers: string[][]; body: string };
async function __devAsked(req: Request): Promise<string> {
  const bytes = await req.bytes();
  let out =
    '{"method":' +
    JSON.stringify(req.method) +
    ',"url":' +
    JSON.stringify(req.url) +
    ',"headers":[';
  for (let i: usize = 0; i < req.headers.names.length; i++) {
    if (i > 0) out += ",";
    out +=
      "[" +
      JSON.stringify(req.headers.names[i]!) +
      "," +
      JSON.stringify(req.headers.__values[i]!) +
      "]";
  }
  return out + '],"body":' + JSON.stringify(bytes.toBase64()) + "}";
}
@blocking
function __devCall(asked: string): string {
  const given = unsafe { fishdev_host_call(cString(asked)) };
  const text = unsafe { fromCString(given) };
  unsafe {
    fishdev_host_free(given);
  }
  return text;
}
function __devAnswered(text: string): Response throws JsonError | TypeError {
  const r = JSON.parse<__DevReply>(text);
  let headers = new Headers();
  for (const pair of r.headers)
    if (pair.length === 2) headers.append(pair[0]!.clone(), pair[1]!.clone());
  return new Response(u8.fromBase64(r.body), { status: r.status, headers });
}
// The dashboard's page, or with `state` what it shows, as JSON.
function __devDashboard(state: boolean): string {
  const given = unsafe { state ? fishdev_host_state() : fishdev_host_page() };
  const text = unsafe { fromCString(given) };
  unsafe {
    fishdev_host_free(given);
  }
  return text;
}
function __devLoopbackIp(addr: string): boolean {
  const low = addr.toLowerCase();
  if (low === "::1") return true;
  const v4 = low.startsWith("::ffff:") ? low.slice(7) : low;
  if (!v4.startsWith("127.")) return false;
  const parts = v4.split(".");
  if (parts.length !== 4) return false;
  for (const p of parts) {
    if (p.length === 0 || p.length > 3) return false;
    let n: i64 = 0;
    for (let i: usize = 0; i < p.length; i++) {
      const c = p.charCodeAt(i) as i64;
      if (c < 48 || c > 57) return false;
      n = n * 10 + (c - 48);
    }
    if (n > 255) return false;
  }
  return true;
}
function __devLoopbackHost(host: string): boolean {
  const trimmed = host.trim();
  if (trimmed.length === 0) return false;
  if (trimmed.startsWith("[")) {
    const close = trimmed.indexOf("]");
    if (close < 0) return false;
    const rest = trimmed.slice(close + 1);
    if (rest.length > 0 && !rest.startsWith(":")) return false;
    return __devLoopbackIp(trimmed.slice(1, close));
  }
  const colon = trimmed.indexOf(":");
  const name = (colon < 0 ? trimmed : trimmed.slice(0, colon)).toLowerCase();
  if (name === "localhost") return true;
  return __devLoopbackIp(name);
}
function __devLoopback(req: Ref<Request>): boolean {
  if (!__devLoopbackIp(req.remoteAddr.clone())) return false;
  const host = req.headers.get("host");
  if (host === null) return false;
  return __devLoopbackHost(host);
}
function __devStart(control: string): i64 {
  return unsafe { fishdev_host_start(cString(control)) };
}
async function __devHost(control: string): Promise<void> throws IoError {
  if (__devStart(control) !== 0)
    throw new IoError("fishc dev: the host has no handlers to load");
  const port = await spawnBlocking(() => unsafe { fishdev_host_port() });
  const hostname = unsafe { fromCString(fishdev_host_hostname()) };
  const shown = hostname === "0.0.0.0" ? "localhost" : hostname.clone();
  // No idle or header timeout: a connection the host keeps waits out each reload's build, which can
  // take longer than serve's defaults.
  const server = await serve(
    {
      hostname,
      port,
      idleTimeout: 0,
      headerTimeout: 0,
      onListen: (info: ServeInfo) => {
        const at = "http://" + shown + ":" + String(info.port);
        console.error("[fishc] serving on " + at);
        console.error("[fishc] dashboard on " + at + "/_fishc");
      },
    },
    async (req: Request) => {
      if (req.path === "/_fishc" || req.path.startsWith("/_fishc/")) {
        if (!__devLoopback(req))
          return new Response("Forbidden\n", { status: 403 });
        if (req.path === "/_fishc" || req.path === "/_fishc/state") {
          const state = req.path === "/_fishc/state";
          let headers = new Headers();
          headers.set(
            "content-type",
            state ? "application/json" : "text/html; charset=utf-8",
          );
          headers.set("cache-control", "no-store");
          return new Response(__devDashboard(state), { status: 200, headers });
        }
      }
      const asked = await __devAsked(req);
      const given = await spawnBlocking(() => __devCall(asked));
      try {
        return __devAnswered(given);
      } catch (_e) {
        return new Response(
          "fishc dev: the handlers gave a reply the host couldn't read\n",
          { status: 502 },
        );
      }
    },
  );
  await server.finished;
}
