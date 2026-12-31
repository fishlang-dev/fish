declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

export type TestClientOptions = {
  cookies?: boolean;
};

// Requests sent to a Router in process through its handle, with no socket: its middleware, routes
// and notFound answer as they would under serve, for tests. The client owns the router, as its
// handler, since a Router can't be cloned and a request run on a task of its own takes a clone.
export class TestClient {
  private handler: ServeHandler;
  private jar: CookieJar | null;

  constructor(router: Router, options?: TestClientOptions) {
    this.handler = router.handler();
    this.jar = options?.cookies === true ? new CookieJar() : null;
  }

  // The CookieJar when cookies are enabled, or null when disabled. Its clones share the same
  // stored cookies, so reading or modifying it reflects the client's live jar.
  get cookies(): CookieJar | null {
    return this.jar === null ? null : this.jar!.clone();
  }

  get cookieJar(): CookieJar | null {
    return this.jar === null ? null : this.jar!.clone();
  }

  // Removes all cookies currently stored in the client's jar (a no-op when cookies are disabled).
  clearCookies(): void {
    if (this.jar !== null) this.jar!.clear();
  }

  // A path is sent to http://localhost; a full URL or a Request is sent as it is.
  async fetch(
    input: string | Request,
    init?: RequestInit | Request,
  ): Promise<Response> {
    const req =
      input instanceof Request
        ? __requestWith(input, init)
        : new Request(TestClient.url(input), init);
    const res = await this.run(req);
    return res;
  }

  // The message of the panic the request ends in, or "" when the router answers it. The request
  // runs on a task of its own, as under serve, so its panic ends only that task.
  async panicOf(
    input: string | Request,
    init?: RequestInit | Request,
  ): Promise<string> {
    let req =
      input instanceof Request
        ? __requestWith(input, init)
        : new Request(TestClient.url(input), init);
    const cookie = this.cookieHeaderFor(
      req.url.clone(),
      req.headers.get("cookie"),
    );
    if (cookie !== null) req.headers.set("cookie", cookie);
    try {
      await spawn(__testClientSend(this.handler.clone(), req)).join();
      return "";
    } catch (e) {
      return e.message.clone();
    }
  }

  async get(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("GET", path, init);
    return res;
  }

  async post(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("POST", path, init);
    return res;
  }

  async put(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("PUT", path, init);
    return res;
  }

  async patch(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("PATCH", path, init);
    return res;
  }

  async delete(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("DELETE", path, init);
    return res;
  }

  // Opens a WebSocket route through the router and the server's own frame/session code in
  // process, with no TCP port. Throws if the route does not answer 101 Switching Protocols.
  async ws(
    input: string | Request,
    init?: TestWebSocketInit,
  ): Promise<TestWebSocket> throws Error {
    let req =
      input instanceof Request
        ? input.clone()
        : new Request(TestClient.url(input));
    if (init !== null && init.headers !== null) {
      const extra = new Headers(init.headers.clone());
      extra.forEach((value: string, name: string) => {
        req.headers.set(name, value);
      });
    }
    const key = __testWsKey();
    req.headers.set("upgrade", "websocket");
    req.headers.set("connection", "Upgrade");
    req.headers.set("sec-websocket-version", "13");
    req.headers.set("sec-websocket-key", key.clone());
    if (init !== null && init.protocols !== null && init.protocols.length > 0) {
      req.headers.set("sec-websocket-protocol", init.protocols.join(", "));
    }
    const res = await this.run(req);
    const upgrade = res.__upgrade();
    if (res.status !== 101 || upgrade === null) {
      throw new Error(
        "WebSocket upgrade failed: server answered " + String(res.status),
      );
    }
    const expected = __wsAccept(key);
    const gotAccept = res.headers.get("sec-websocket-accept");
    if (expected !== null && gotAccept !== expected) {
      throw new Error(
        "WebSocket upgrade failed: invalid Sec-WebSocket-Accept header",
      );
    }
    const timeoutMs = init?.timeoutMs ?? 5000;
    assert(timeoutMs >= 0, "TestClient.ws timeoutMs can't be negative");
    const pair = __wsPipePair();
    const stop = new AbortController();
    const done = new AbortController();
    const session = spawn(
      __testWsRun(upgrade, pair.server, stop.signal.clone(), done.clone()),
    );
    const protocol = res.headers.get("sec-websocket-protocol") ?? "";
    return new TestWebSocket(
      pair.client,
      res.status,
      res.headers,
      protocol,
      stop,
      done,
      session,
      timeoutMs,
    );
  }

  // Opens a Server-Sent Events route through the router in process, with no TCP port.
  // Throws if the route does not answer 200 with Content-Type text/event-stream.
  async sse(
    input: string | Request,
    init?: TestSseInit,
  ): Promise<TestEventStream> throws Error {
    const stop = new AbortController();
    let req: Request;
    if (input instanceof Request) {
      req = __requestWith(input, { signal: stop.signal.clone() });
      if (init !== null && init.method !== null) req.method = init.method;
      if (init !== null && init.headers !== null) {
        const extra = new Headers(init.headers.clone());
        extra.forEach((value: string, name: string) => {
          req.headers.set(name, value);
        });
      }
    } else {
      let reqInit: RequestInit = {
        method: init?.method ?? "GET",
        signal: stop.signal.clone(),
      };
      if (init !== null && init.headers !== null)
        reqInit.headers = init.headers.clone();
      if (init !== null && init.body !== null)
        reqInit.body = init.body.clone();
      req = new Request(TestClient.url(input), reqInit);
    }
    if (!req.headers.has("accept"))
      req.headers.set("accept", "text/event-stream");
    const lastId = init?.lastEventId ?? "";
    if (lastId.length > 0) req.headers.set("last-event-id", lastId.clone());
    const timeoutMs = init?.timeoutMs ?? 5000;
    assert(timeoutMs >= 0, "TestClient.sse timeoutMs can't be negative");
    const res = await this.run(req);
    if (res.status !== 200) {
      throw new Error(
        "SSE stream failed: server answered " + String(res.status),
      );
    }
    const ct = (res.headers.get("content-type") ?? "")
      .split(";")[0]
      .trim()
      .toLowerCase();
    if (ct !== "text/event-stream") {
      throw new Error(
        "SSE stream failed: expected content-type 'text/event-stream', got '" +
          ct +
          "'",
      );
    }
    const chunks = new Channel<u8[]>(32);
    const body = res.body;
    let pumps: JoinHandle<void>[] = [];
    if (body !== null) {
      pumps.push(spawn(__testSsePump(body, chunks.clone(), stop.signal.clone())));
    } else {
      chunks.close();
    }
    return new TestEventStream(
      res.status,
      res.headers,
      chunks,
      stop,
      pumps,
      lastId,
      timeoutMs,
    );
  }

  // The helper's method wins over one init gives.
  private async send(
    method: string,
    path: string,
    init?: RequestInit | Request,
  ): Promise<Response> {
    let req = new Request(TestClient.url(path), init);
    req.method = method;
    const res = await this.run(req);
    return res;
  }

  // While tracing is on, the request runs under a server span as serve's requests do, so a test
  // sees the spans a served request would make.
  private async run(req: Request): Promise<Response> {
    const reqUrl = req.url.clone();
    const cookie = this.cookieHeaderFor(
      reqUrl.clone(),
      req.headers.get("cookie"),
    );
    if (cookie !== null) req.headers.set("cookie", cookie);
    let traced: __traceRecord[] = [];
    let outer: i64[] = [];
    if (__traceOn()) {
      outer = __traceWords();
      traced.push(__traceRequest(req));
    }
    const res = await __testClientSend(this.handler.clone(), req);
    this.storeCookies(
      res.headers.getSetCookie(),
      res.url.length > 0 ? res.url.clone() : reqUrl,
    );
    if (traced.length > 0) {
      __traceEnter(outer);
      __traceServed(traced, res.status);
    }
    return res;
  }

  private cookieHeaderFor(url: string, existing: string | null): string | null {
    if (this.jar === null) return null;
    const cookieUrl = __testClientCookieUrl(url);
    const kept = this.jar!.getCookieString(cookieUrl);
    if (kept.length === 0) return null;
    const merged = __testClientMergeCookies(existing, kept);
    return merged.length > 0 ? merged : null;
  }

  private storeCookies(lines: string[], url: string): void {
    if (this.jar === null) return;
    const cookieUrl = __testClientCookieUrl(url);
    for (const line of lines) {
      this.jar!.setCookie(line, cookieUrl.clone());
    }
  }

  private static url(input: string): string {
    return input.startsWith("/") ? "http://localhost" + input : input;
  }
}

function __testClientCookieUrl(url: string): string {
  if (url.startsWith("/")) return "http://localhost" + url;
  const lower = url.toLowerCase();
  if (lower.startsWith("ws://")) return "http://" + url.slice(5);
  if (lower.startsWith("wss://")) return "https://" + url.slice(6);
  return url;
}

// Merges jar cookies with an explicit Cookie header, keeping explicit values on name collisions
// without duplicating names.
function __testClientMergeCookies(own: string | null, kept: string): string {
  if (kept.length === 0) return own ?? "";
  if (own === null) return kept;
  const trimmedOwn = own.trim();
  if (trimmedOwn.length === 0) return kept;
  let seen = new Set<string>();
  for (const part of trimmedOwn.split(";")) {
    const eq = part.indexOf("=");
    if (eq > 0) {
      const name = part.slice(0, eq).trim();
      if (name.length > 0) seen.add(name);
    }
  }
  let added: string[] = [];
  for (const part of kept.split(";")) {
    const trimmed = part.trim();
    if (trimmed.length === 0) continue;
    const eq = trimmed.indexOf("=");
    const name = eq > 0 ? trimmed.slice(0, eq).trim() : "";
    if (name.length === 0 || !seen.has(name)) added.push(trimmed);
  }
  if (added.length === 0) return trimmedOwn;
  return trimmedOwn + "; " + added.join("; ");
}

async function __testClientSend(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  const res = await handler(req);
  return res;
}

export function testClient(
  router: Router,
  options?: TestClientOptions,
): TestClient {
  return new TestClient(router, options);
}

// A route `fuzzRoutes` found panicking or answering 500 or above: its method and path as the
// program's OpenAPI document writes them, the request's path and body, and the status, or 0 with
// the panic's message.
export type RouteFailure = {
  method: string;
  route: string;
  path: string;
  body: string;
  status: i64;
  panic: string;
};
export type RouteFuzzReport = {
  routes: i64;
  requests: i64;
  failures: RouteFailure[];
};
export type RouteFuzzOptions = { runs?: i64; seed?: i64 };

// Sends `runs` requests (100 unless given) to each of the program's routes, made from their types
// as its OpenAPI document gives them, each in a task of its own, as `fishc fuzz routes` does. The
// same seed sends the same requests; the clock seeds it unless one is given.
export async function fuzzRoutes(
  router: Router,
  options?: RouteFuzzOptions,
): Promise<RouteFuzzReport> {
  const runs = options?.runs ?? 100;
  const seed = (options?.seed ?? Date.now()) as u64;
  const report = await __fuzzRoutes(router.handler(), runs, seed);
  return report;
}

export type TestWebSocketInit = {
  headers?: HeadersInit;
  protocols?: string[];
  timeoutMs?: i64;
};

export type TestWebSocketClose = {
  code: i64;
  reason: string;
};

type __testWsState = {
  buffer: u8[];
  at: i64;
  fragKind: i64;
  fragData: u8[];
  fragCount: i64;
  closed: boolean;
  sentClose: boolean;
  closeCode: i64;
  closeReason: string;
  session: JoinHandle<void>[];
};

function __testWsKey(): string {
  let nonce: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(nonce[0]), 16 as usize);
  }
  const alpha =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  let out = "";
  let i: usize = 0;
  while (i + 3 <= 16) {
    const n =
      ((nonce[i] as i64) << 16) |
      ((nonce[i + 1] as i64) << 8) |
      (nonce[i + 2] as i64);
    out =
      out +
      alpha.charAt((n >> 18) & 63) +
      alpha.charAt((n >> 12) & 63) +
      alpha.charAt((n >> 6) & 63) +
      alpha.charAt(n & 63);
    i += 3;
  }
  const last = nonce[15] as i64;
  out = out + alpha.charAt((last >> 2) & 63) + alpha.charAt((last << 4) & 63) + "==";
  return out;
}

// A masked client frame per RFC 6455, matching what the server's frame reader expects.
function __testWsMaskFrame(opcode: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let mask: u8[] = [0 as u8, 0 as u8, 0 as u8, 0 as u8];
  unsafe {
    fsh_rt_random_fill(mutPtrOf(mask[0]), 4 as usize);
  }
  let out: u8[] = [];
  out.reserve(n + 14);
  out.push((128 | opcode) as u8);
  if (n < 126) out.push((128 | n) as u8);
  else if (n < 65536) {
    out.push(254 as u8);
    out.push((n >> 8) as u8);
    out.push((n & 255) as u8);
  } else {
    out.push(255 as u8);
    for (let shift = 56; shift >= 0; shift -= 8)
      out.push(((n >> shift) & 255) as u8);
  }
  for (const b of mask) out.push(b);
  for (let i = 0; i < n; i++)
    out.push(payload[i as usize] ^ mask[(i & 3) as usize]);
  return out;
}

async function __testWsRun(
  upgrade: __wsUpgrade,
  server: __WsPipe,
  stop: AbortSignal,
  done: AbortController,
): Promise<void> {
  const empty: u8[] = [];
  try {
    await upgrade(server, empty, stop);
  } finally {
    done.abort();
  }
}

async function __testWsJoin(handle: JoinHandle<void>): Promise<boolean> {
  try {
    await handle.join();
  } catch (_e) {}
  return true;
}

// An in-process WebSocket client connected directly to a Router's upgrade session over an
// in-memory pipe, with per-wait timeouts and close code/reason reporting.
export class TestWebSocket {
  #pipe: __WsPipe;
  #status: i64;
  #headers: Headers;
  #protocol: string;
  #stop: AbortController;
  #done: AbortController;
  #timeoutMs: i64;
  #state: Lock<__testWsState>;

  constructor(
    pipe: __WsPipe,
    status: i64,
    headers: Headers,
    protocol: string,
    stop: AbortController,
    done: AbortController,
    session: JoinHandle<void>,
    timeoutMs: i64,
  ) {
    this.#pipe = pipe;
    this.#status = status;
    this.#headers = headers;
    this.#protocol = protocol;
    this.#stop = stop;
    this.#done = done;
    this.#timeoutMs = timeoutMs;
    const sessions: JoinHandle<void>[] = [session];
    this.#state = new Lock<__testWsState>({
      buffer: [],
      at: 0,
      fragKind: 0,
      fragData: [],
      fragCount: 0,
      closed: false,
      sentClose: false,
      closeCode: 0,
      closeReason: "",
      session: sessions,
    });
  }

  get status(): i64 {
    return this.#status;
  }

  get headers(): Headers {
    return this.#headers.clone();
  }

  get protocol(): string {
    return this.#protocol.clone();
  }

  get closed(): boolean {
    return this.#state.update((s) => s.closed);
  }

  get closeCode(): i64 {
    return this.#state.update((s) => s.closeCode);
  }

  get closeReason(): string {
    return this.#state.update((s) => s.closeReason.clone());
  }

  async send(data: string | u8[]): Promise<void> throws Error {
    const opcode = typeof data === "string" ? 1 : 2;
    const payload = __httpBody(data);
    await this.writeFrame(opcode, payload);
  }

  async sendText(text: string): Promise<void> throws Error {
    await this.send(text);
  }

  async sendBytes(bytes: u8[]): Promise<void> throws Error {
    await this.send(bytes);
  }

  async ping(payload?: string | u8[]): Promise<void> throws Error {
    let bytes: u8[] = [];
    if (payload !== null) bytes = __httpBody(payload);
    assert(bytes.length <= 125, "a WebSocket ping carries at most 125 bytes");
    await this.writeFrame(9, bytes);
  }

  // Waits for the next message from the server up to timeoutMs, returning null once closed.
  async receive(timeoutMs?: i64): Promise<string | u8[] | null> throws Error {
    const ms = timeoutMs ?? this.#timeoutMs;
    assert(ms >= 0, "TestWebSocket timeoutMs can't be negative");
    if (this.#state.update((s) => s.closed)) return null;
    const deadline = ms > 0 ? Date.now() + ms : 0;
    return await this.readMessage(deadline, ms);
  }

  async receiveText(timeoutMs?: i64): Promise<string> throws Error {
    const msg = await this.receive(timeoutMs);
    if (msg === null) throw new Error("WebSocket closed before a text message arrived");
    if (typeof msg !== "string")
      throw new Error("WebSocket received a binary message, expected text");
    return msg;
  }

  async receiveBytes(timeoutMs?: i64): Promise<u8[]> throws Error {
    const msg = await this.receive(timeoutMs);
    if (msg === null) throw new Error("WebSocket closed before a binary message arrived");
    if (typeof msg === "string")
      throw new Error("WebSocket received a text message, expected binary");
    return msg;
  }

  // Sends a close frame and waits for the server's close frame and session teardown.
  async close(
    code?: i64,
    reason?: string,
    timeoutMs?: i64,
  ): Promise<TestWebSocketClose> throws Error {
    const c = code ?? 1000;
    const r = reason ?? "";
    assert(
      c === 1000 || (c >= 3000 && c <= 4999),
      "a WebSocket close code is 1000 or one of 3000 to 4999, not " + String(c),
    );
    assert(
      new TextEncoder().encode(r).length <= 123,
      "a WebSocket close reason takes at most 123 bytes of UTF-8",
    );
    const ms = timeoutMs ?? this.#timeoutMs;
    assert(ms >= 0, "TestWebSocket timeoutMs can't be negative");
    if (this.#state.update((s) => s.closed)) {
      return this.#state.update((s): TestWebSocketClose => ({
        code: s.closeCode,
        reason: s.closeReason.clone(),
      }));
    }
    const alreadySent = this.#state.update((s): boolean => {
      if (s.sentClose) return true;
      s.sentClose = true;
      return false;
    });
    if (!alreadySent) {
      const frame = __testWsMaskFrame(8, __wsClosing(c, r));
      try {
        await this.#pipe.tx.send(frame, this.#pipe.closed.signal.clone());
      } catch (_e) {}
    }
    const deadline = ms > 0 ? Date.now() + ms : 0;
    try {
      while (!this.#state.update((s) => s.closed)) {
        const msg = await this.readMessage(deadline, ms);
        if (msg === null) break;
      }
    } catch (_e) {
      // Timed out waiting for server close: abort session and tear down cleanly.
      this.#stop.abort();
      this.#pipe.peerClosed.abort();
      this.#state.update((s) => {
        if (s.closeCode === 0) s.closeCode = 1006;
      });
      await this.finish(0);
    }
    return this.#state.update((s): TestWebSocketClose => ({
      code: s.closeCode,
      reason: s.closeReason.clone(),
    }));
  }

  private async writeFrame(opcode: i64, payload: Ref<u8[]>): Promise<void> throws Error {
    const blocked = this.#state.update((s) => s.closed || s.sentClose);
    if (blocked) throw new Error("WebSocket is closed");
    const frame = __testWsMaskFrame(opcode, payload);
    try {
      await this.#pipe.tx.send(frame, this.#pipe.closed.signal.clone());
    } catch (_e) {
      throw new Error("WebSocket is closed");
    }
  }

  private async sendPong(payload: Ref<u8[]>): Promise<void> {
    if (this.#state.update((s) => s.closed || s.sentClose)) return;
    const frame = __testWsMaskFrame(10, payload);
    try {
      await this.#pipe.tx.send(frame, this.#pipe.closed.signal.clone());
    } catch (_e) {}
  }

  private async echoClose(code: i64): Promise<void> {
    const shouldSend = this.#state.update((s): boolean => {
      if (s.sentClose) return false;
      s.sentClose = true;
      return true;
    });
    if (!shouldSend) return;
    const replyCode = code === 1000 || (code >= 3000 && code <= 4999) ? code : 1000;
    const frame = __testWsMaskFrame(8, __wsClosing(replyCode, ""));
    try {
      await this.#pipe.tx.send(frame, this.#pipe.closed.signal.clone());
    } catch (_e) {}
  }

  private async fill(need: i64, deadline: i64, timeoutMs: i64): Promise<boolean> throws Error {
    while (true) {
      const have = this.#state.update((s) => (s.buffer.length as i64) - s.at);
      if (have >= need) return true;
      let got: u8[] | null = null;
      if (deadline > 0) {
        const left = deadline - Date.now();
        if (left <= 0) {
          throw new Error(
            "WebSocket receive timed out after " + String(timeoutMs) + "ms",
          );
        }
        const sig = AbortSignal.any([
          this.#pipe.closed.signal.clone(),
          AbortSignal.timeout(left),
        ]);
        try {
          got = await this.#pipe.rx.receive(sig);
        } catch (_e) {
          if (this.#pipe.closed.signal.aborted) return false;
          throw new Error(
            "WebSocket receive timed out after " + String(timeoutMs) + "ms",
          );
        }
      } else {
        try {
          got = await this.#pipe.rx.receive(this.#pipe.closed.signal.clone());
        } catch (_e) {
          return false;
        }
      }
      if (got === null) return false;
      if (got.length > 0) {
        this.#state.update((s) => {
          Http1.append(s.buffer, got!);
        });
      }
    }
  }

  private async readMessage(
    deadline: i64,
    timeoutMs: i64,
  ): Promise<string | u8[] | null> throws Error {
    while (true) {
      const started = await this.fill(2, deadline, timeoutMs);
      if (!started) {
        this.#state.update((s) => {
          if (s.closeCode === 0) s.closeCode = 1006;
        });
        await this.finish(500);
        return null;
      }
      const head2 = this.#state.update((s): { first: i64; second: i64 } => ({
        first: s.buffer[s.at as usize] as i64,
        second: s.buffer[(s.at + 1) as usize] as i64,
      }));
      const fin = (head2.first & 128) !== 0;
      const opcode = head2.first & 15;
      if ((head2.first & 112) !== 0) {
        await this.protocolFail(1002, "reserved bits are set");
        return null;
      }
      if ((head2.second & 128) !== 0) {
        await this.protocolFail(1002, "a server's frames must not be masked");
        return null;
      }
      if (opcode > 10 || (opcode > 2 && opcode < 8)) {
        await this.protocolFail(1002, "unknown opcode");
        return null;
      }
      let length = head2.second & 127;
      let head: i64 = 2;
      if (length >= 126) {
        head = length === 126 ? 4 : 10;
        const sized = await this.fill(head, deadline, timeoutMs);
        if (!sized) {
          this.#state.update((s) => {
            if (s.closeCode === 0) s.closeCode = 1006;
          });
          await this.finish(500);
          return null;
        }
        const parsed = this.#state.update((s): i64 => {
          if (head === 10 && ((s.buffer[(s.at + 2) as usize] as i64) & 128) !== 0)
            return -1;
          let len: i64 = 0;
          for (let i = 2; i < head; i++)
            len = (len << 8) | (s.buffer[(s.at + i) as usize] as i64);
          return len;
        });
        if (parsed < 0) {
          await this.protocolFail(1009, "message too big");
          return null;
        }
        length = parsed;
      }
      if (opcode >= 8 && (!fin || length > 125)) {
        await this.protocolFail(1002, "control frames are whole and at most 125 bytes");
        return null;
      }
      const fragLen = this.#state.update((s) => s.fragData.length as i64);
      if (opcode < 8 && length > 16777216 - fragLen) {
        await this.protocolFail(1009, "message too big");
        return null;
      }
      const whole = await this.fill(head + length, deadline, timeoutMs);
      if (!whole) {
        this.#state.update((s) => {
          if (s.closeCode === 0) s.closeCode = 1006;
        });
        await this.finish(500);
        return null;
      }
      const payload = this.#state.update((s): u8[] => {
        const out = Http1.take(s.buffer, s.at + head, s.at + head + length);
        s.at += head + length;
        if (s.at === (s.buffer.length as i64)) {
          s.buffer.splice(0);
          s.at = 0;
        } else if (s.at >= 65536 && s.at * 2 >= (s.buffer.length as i64)) {
          const rest = s.buffer.slice(s.at);
          s.buffer.splice(0);
          for (const b of rest) s.buffer.push(b);
          s.at = 0;
        }
        return out;
      });
      if (opcode === 9) {
        await this.sendPong(payload);
        continue;
      }
      if (opcode === 10) continue;
      if (opcode === 8) {
        if (length === 1) {
          await this.protocolFail(1002, "a close frame's code takes two bytes");
          return null;
        }
        let code: i64 = 1005;
        let reason = "";
        if (length >= 2) {
          code = ((payload[0] as i64) << 8) | (payload[1] as i64);
          const allowed =
            (code >= 1000 && code <= 1003) ||
            (code >= 1007 && code <= 1014) ||
            (code >= 3000 && code <= 4999);
          if (!allowed) {
            await this.protocolFail(1002, "a close code the protocol doesn't allow");
            return null;
          }
          const said = payload.slice(2);
          if (!__wsUtf8(said)) {
            await this.protocolFail(1007, "a close reason must be UTF-8");
            return null;
          }
          reason = new TextDecoder().decode(said);
        }
        this.#state.update((s) => {
          s.closeCode = code;
          s.closeReason = reason.clone();
        });
        await this.echoClose(code);
        await this.finish(500);
        return null;
      }
      // Data frame (opcode 0, 1, or 2).
      const step = this.#state.update((s): { err: i64; why: string; done: u8[] | null; text: boolean } => {
        if (opcode === 0 && s.fragKind === 0)
          return { err: 1002, why: "a continuation frame with no message to continue", done: null, text: false };
        if (opcode !== 0 && s.fragKind !== 0)
          return { err: 1002, why: "a new message began before the last one ended", done: null, text: false };
        if (opcode !== 0) {
          s.fragKind = opcode;
          s.fragCount = 1;
        } else {
          s.fragCount += 1;
          if (s.fragCount > 1024)
            return { err: 1008, why: "too many message fragments", done: null, text: false };
        }
        Http1.append(s.fragData, payload);
        if (!fin) return { err: 0, why: "", done: null, text: false };
        const assembled = s.fragData.splice(0);
        const isText = s.fragKind === 1;
        s.fragKind = 0;
        s.fragCount = 0;
        return { err: 0, why: "", done: assembled, text: isText };
      });
      if (step.err !== 0) {
        await this.protocolFail(step.err, step.why);
        return null;
      }
      if (step.done !== null) {
        if (step.text) {
          if (!__wsUtf8(step.done)) {
            await this.protocolFail(1007, "a text message must be UTF-8");
            return null;
          }
          return new TextDecoder().decode(step.done);
        }
        return step.done;
      }
    }
  }

  private async protocolFail(code: i64, reason: string): Promise<void> {
    this.#state.update((s) => {
      s.closeCode = code;
      s.closeReason = reason.clone();
    });
    const shouldSend = this.#state.update((s): boolean => {
      if (s.sentClose) return false;
      s.sentClose = true;
      return true;
    });
    if (shouldSend) {
      const frame = __testWsMaskFrame(8, __wsClosing(code, reason));
      try {
        await this.#pipe.tx.send(frame, this.#pipe.closed.signal.clone());
      } catch (_e) {}
    }
    await this.finish(500);
  }

  private async finish(waitMs: i64): Promise<void> {
    // Abort clientClosed before closing client.tx so no concurrent client send can panic on a
    // closed channel. Never close client.rx (s2c) from the receiver side: only the server closes
    // its tx once its writer finishes.
    this.#pipe.closed.abort();
    this.#pipe.tx.close();
    if (!this.#done.signal.aborted) {
      if (waitMs > 0) {
        const either = AbortSignal.any([
          this.#done.signal.clone(),
          AbortSignal.timeout(waitMs),
        ]);
        await Http1.abortOf(either);
      }
      if (!this.#done.signal.aborted) {
        this.#stop.abort();
        this.#pipe.peerClosed.abort();
      }
    }
    const handle = this.#state.update((s) => s.session.pop());
    if (handle !== null) await __testWsJoin(handle);
    this.#state.update((s) => {
      s.closed = true;
      s.buffer.splice(0);
      s.fragData.splice(0);
    });
  }
}

export type TestSseInit = {
  method?: string;
  headers?: HeadersInit;
  body?: string | u8[];
  lastEventId?: string;
  timeoutMs?: i64;
};

export type TestSseEvent = {
  event: string;
  data: string;
  id: string;
  retry: i64 | null;
};

type __testSseState = {
  eventType: string;
  data: string;
  sawData: boolean;
  eventRetry: i64 | null;
  lastId: string;
  lastRetry: i64 | null;
  cr: boolean;
  begun: boolean;
  line: u8[];
  pending: TestSseEvent[];
  closed: boolean;
  pump: JoinHandle<void>[];
};

async function __testSsePump(
  body: ReadableStream<u8[]>,
  chunks: Channel<u8[]>,
  stop: AbortSignal,
): Promise<void> {
  try {
    let reader = body.getReader();
    while (!stop.aborted) {
      const got = await Promise.race([
        __testSseReadNext(reader),
        __testSseStopped(stop),
      ]);
      if (got === null) break;
      if (got.length > 0) {
        try {
          await chunks.send(got, stop.clone());
        } catch (_e) {
          break;
        }
      }
    }
    if (stop.aborted) {
      try {
        await reader.cancel();
      } catch (_e) {}
    }
  } catch (_e) {}
  chunks.close();
}

async function __testSseReadNext(
  reader: Ref<ReadableStreamDefaultReader<u8[]>>,
): Promise<u8[] | null> {
  try {
    const r = await reader.read();
    if (r.done === true) return null;
    return r.value;
  } catch (_e) {
    return null;
  }
}

async function __testSseStopped(stop: Ref<AbortSignal>): Promise<u8[] | null> {
  await Http1.abortOf(stop);
  return null;
}

// An in-process Server-Sent Events reader consuming a Router's text/event-stream response with
// per-wait timeouts, event parsing, and clean cancellation.
export class TestEventStream {
  #status: i64;
  #headers: Headers;
  #chunks: Channel<u8[]>;
  #stop: AbortController;
  #timeoutMs: i64;
  #state: Lock<__testSseState>;

  constructor(
    status: i64,
    headers: Headers,
    chunks: Channel<u8[]>,
    stop: AbortController,
    pumps: JoinHandle<void>[],
    lastId: string,
    timeoutMs: i64,
  ) {
    this.#status = status;
    this.#headers = headers;
    this.#chunks = chunks;
    this.#stop = stop;
    this.#timeoutMs = timeoutMs;
    this.#state = new Lock<__testSseState>({
      eventType: "",
      data: "",
      sawData: false,
      eventRetry: null,
      lastId: lastId,
      lastRetry: null,
      cr: false,
      begun: false,
      line: [],
      pending: [],
      closed: false,
      pump: pumps,
    });
  }

  get status(): i64 {
    return this.#status;
  }

  get headers(): Headers {
    return this.#headers.clone();
  }

  get lastEventId(): string {
    return this.#state.update((s) => s.lastId.clone());
  }

  get retry(): i64 | null {
    return this.#state.update((s) => s.lastRetry);
  }

  get closed(): boolean {
    return this.#state.update((s) => s.closed);
  }

  // Reads the next parsed SSE event up to timeoutMs, or null when the stream ends or is closed.
  async next(timeoutMs?: i64): Promise<TestSseEvent | null> throws Error {
    const ms = timeoutMs ?? this.#timeoutMs;
    assert(ms >= 0, "TestEventStream timeoutMs can't be negative");
    const ready = this.#state.update((s): TestSseEvent | null =>
      s.pending.length > 0 ? s.pending.shift()! : null,
    );
    if (ready !== null) return ready;
    if (this.#state.update((s) => s.closed)) return null;
    const deadline = ms > 0 ? Date.now() + ms : 0;
    while (true) {
      let chunk: u8[] | null = null;
      if (deadline > 0) {
        const left = deadline - Date.now();
        if (left <= 0) {
          throw new Error(
            "SSE receive timed out after " + String(ms) + "ms",
          );
        }
        const sig = AbortSignal.any([
          this.#stop.signal.clone(),
          AbortSignal.timeout(left),
        ]);
        try {
          chunk = await this.#chunks.receive(sig);
        } catch (_e) {
          if (this.#stop.signal.aborted) {
            await this.close();
            return null;
          }
          throw new Error(
            "SSE receive timed out after " + String(ms) + "ms",
          );
        }
      } else {
        try {
          chunk = await this.#chunks.receive(this.#stop.signal.clone());
        } catch (_e) {
          await this.close();
          return null;
        }
      }
      if (chunk === null) {
        await this.close();
        return null;
      }
      this.feed(chunk);
      const next = this.#state.update((s): TestSseEvent | null =>
        s.pending.length > 0 ? s.pending.shift()! : null,
      );
      if (next !== null) return next;
    }
  }

  // Collects events until the stream ends or limit events are read.
  async collect(limit?: i64, timeoutMs?: i64): Promise<TestSseEvent[]> throws Error {
    let out: TestSseEvent[] = [];
    while (limit === null || (out.length as i64) < limit) {
      const ev = await this.next(timeoutMs);
      if (ev === null) break;
      out.push(ev);
    }
    return out;
  }

  // Cancels the stream, aborts the request signal, and joins the pump task cleanly.
  async close(): Promise<void> {
    this.#stop.abort();
    const pump = this.#state.update((s) => {
      s.closed = true;
      return s.pump.pop();
    });
    if (pump !== null) {
      try {
        await pump.join();
      } catch (_e) {}
    }
    this.#state.update((s) => {
      s.line.splice(0);
    });
  }

  private feed(bytes: Ref<u8[]>) {
    this.#state.update((s) => {
      for (const b of bytes) {
        if (b === 10 && s.cr) {
          s.cr = false;
          continue;
        }
        s.cr = b === 13;
        if (b !== 10 && b !== 13) {
          s.line.push(b);
          continue;
        }
        let line = new TextDecoder().decode(s.line.splice(0));
        if (!s.begun) {
          s.begun = true;
          if (line.startsWith("\uFEFF")) line = line.slice(1);
        }
        if (line.length === 0) {
          if (s.sawData) {
            let data = s.data.clone();
            if (data.endsWith("\n"))
              data = data.slice(0, (data.length as i64) - 1);
            s.pending.push({
              event: s.eventType.length > 0 ? s.eventType.clone() : "message",
              data: data,
              id: s.lastId.clone(),
              retry: s.eventRetry,
            });
          }
          s.eventType = "";
          s.data = "";
          s.sawData = false;
          s.eventRetry = null;
          continue;
        }
        if (line.startsWith(":")) continue;
        const colon = line.indexOf(":");
        const field = colon < 0 ? line.clone() : line.slice(0, colon);
        let value = colon < 0 ? "" : line.slice(colon + 1);
        if (value.startsWith(" ")) value = value.slice(1);
        if (field === "data") {
          s.data = s.data + value + "\n";
          s.sawData = true;
        } else if (field === "event") {
          s.eventType = value;
        } else if (field === "id") {
          if (!value.includes("\x00")) s.lastId = value;
        } else if (field === "retry") {
          const ms = Http1.digits(value);
          if (ms >= 0 && value.length > 0) {
            s.eventRetry = ms;
            s.lastRetry = ms;
          }
        }
      }
    });
  }
}
