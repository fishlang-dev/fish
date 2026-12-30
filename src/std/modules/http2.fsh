import { shutdown } from "std:process";

// Node's node:http2 async subset over std's HTTP/2 implementation: connect with a multiplexed
// ClientHttp2Session and ClientHttp2Stream, plus createServer and createSecureServer over serve.

export type Http2Headers = Record<string, string | i64>;
export type IncomingHttpHeaders = Record<string, string>;

export type Http2Response = {
  status: i64;
  headers: IncomingHttpHeaders;
  trailers: IncomingHttpHeaders;
};

export type ClientSessionOptions = {
  ca?: string;
  servername?: string;
  signal?: AbortSignal;
  maxHeaderListSize?: i64;
};

export type ClientStreamOptions = {
  endStream?: boolean;
};

export type ServerOptions = {
  maxHeaderSize?: i64;
  maxBodySize?: i64;
  idleTimeout?: i64;
};

export type SecureServerOptions = {
  cert: string;
  key: string;
  maxHeaderSize?: i64;
  maxBodySize?: i64;
  idleTimeout?: i64;
};

export type ServerListenOptions = {
  port?: i64;
  host?: string;
  signal?: AbortSignal;
};

export type AddressInfo = {
  address: string;
  family: string;
  port: i64;
};

export type Http2RequestHandler = (
  req: Http2ServerRequest,
  res: Http2ServerResponse,
) => Promise<void>;

// Standard HTTP/2 constants matching Node's http2.constants.
export const constants = {
  // Error codes (RFC 9113 / nghttp2)
  NGHTTP2_NO_ERROR: 0,
  NGHTTP2_PROTOCOL_ERROR: 1,
  NGHTTP2_INTERNAL_ERROR: 2,
  NGHTTP2_FLOW_CONTROL_ERROR: 3,
  NGHTTP2_SETTINGS_TIMEOUT: 4,
  NGHTTP2_STREAM_CLOSED: 5,
  NGHTTP2_FRAME_SIZE_ERROR: 6,
  NGHTTP2_REFUSED_STREAM: 7,
  NGHTTP2_CANCEL: 8,
  NGHTTP2_COMPRESSION_ERROR: 9,
  NGHTTP2_CONNECT_ERROR: 10,
  NGHTTP2_ENHANCE_YOUR_CALM: 11,
  NGHTTP2_INADEQUATE_SECURITY: 12,
  NGHTTP2_HTTP_1_1_REQUIRED: 13,

  // Pseudo-headers and standard HTTP/2 header names
  HTTP2_HEADER_STATUS: ":status",
  HTTP2_HEADER_METHOD: ":method",
  HTTP2_HEADER_AUTHORITY: ":authority",
  HTTP2_HEADER_SCHEME: ":scheme",
  HTTP2_HEADER_PATH: ":path",
  HTTP2_HEADER_PROTOCOL: ":protocol",
  HTTP2_HEADER_ACCEPT_CHARSET: "accept-charset",
  HTTP2_HEADER_ACCEPT_ENCODING: "accept-encoding",
  HTTP2_HEADER_ACCEPT_LANGUAGE: "accept-language",
  HTTP2_HEADER_ACCEPT_RANGES: "accept-ranges",
  HTTP2_HEADER_ACCEPT: "accept",
  HTTP2_HEADER_ACCESS_CONTROL_ALLOW_CREDENTIALS:
    "access-control-allow-credentials",
  HTTP2_HEADER_ACCESS_CONTROL_ALLOW_HEADERS: "access-control-allow-headers",
  HTTP2_HEADER_ACCESS_CONTROL_ALLOW_METHODS: "access-control-allow-methods",
  HTTP2_HEADER_ACCESS_CONTROL_ALLOW_ORIGIN: "access-control-allow-origin",
  HTTP2_HEADER_ACCESS_CONTROL_EXPOSE_HEADERS: "access-control-expose-headers",
  HTTP2_HEADER_ACCESS_CONTROL_MAX_AGE: "access-control-max-age",
  HTTP2_HEADER_ACCESS_CONTROL_REQUEST_HEADERS:
    "access-control-request-headers",
  HTTP2_HEADER_ACCESS_CONTROL_REQUEST_METHOD: "access-control-request-method",
  HTTP2_HEADER_AGE: "age",
  HTTP2_HEADER_ALLOW: "allow",
  HTTP2_HEADER_AUTHORIZATION: "authorization",
  HTTP2_HEADER_CACHE_CONTROL: "cache-control",
  HTTP2_HEADER_CONNECTION: "connection",
  HTTP2_HEADER_CONTENT_DISPOSITION: "content-disposition",
  HTTP2_HEADER_CONTENT_ENCODING: "content-encoding",
  HTTP2_HEADER_CONTENT_LANGUAGE: "content-language",
  HTTP2_HEADER_CONTENT_LENGTH: "content-length",
  HTTP2_HEADER_CONTENT_LOCATION: "content-location",
  HTTP2_HEADER_CONTENT_RANGE: "content-range",
  HTTP2_HEADER_CONTENT_TYPE: "content-type",
  HTTP2_HEADER_COOKIE: "cookie",
  HTTP2_HEADER_DATE: "date",
  HTTP2_HEADER_ETAG: "etag",
  HTTP2_HEADER_EXPECT: "expect",
  HTTP2_HEADER_EXPIRES: "expires",
  HTTP2_HEADER_FROM: "from",
  HTTP2_HEADER_HOST: "host",
  HTTP2_HEADER_IF_MATCH: "if-match",
  HTTP2_HEADER_IF_MODIFIED_SINCE: "if-modified-since",
  HTTP2_HEADER_IF_NONE_MATCH: "if-none-match",
  HTTP2_HEADER_IF_RANGE: "if-range",
  HTTP2_HEADER_IF_UNMODIFIED_SINCE: "if-unmodified-since",
  HTTP2_HEADER_KEEP_ALIVE: "keep-alive",
  HTTP2_HEADER_LAST_MODIFIED: "last-modified",
  HTTP2_HEADER_LINK: "link",
  HTTP2_HEADER_LOCATION: "location",
  HTTP2_HEADER_MAX_FORWARDS: "max-forwards",
  HTTP2_HEADER_ORIGIN: "origin",
  HTTP2_HEADER_PROXY_AUTHENTICATE: "proxy-authenticate",
  HTTP2_HEADER_PROXY_AUTHORIZATION: "proxy-authorization",
  HTTP2_HEADER_PROXY_CONNECTION: "proxy-connection",
  HTTP2_HEADER_RANGE: "range",
  HTTP2_HEADER_REFERER: "referer",
  HTTP2_HEADER_REFRESH: "refresh",
  HTTP2_HEADER_RETRY_AFTER: "retry-after",
  HTTP2_HEADER_SERVER: "server",
  HTTP2_HEADER_SET_COOKIE: "set-cookie",
  HTTP2_HEADER_STRICT_TRANSPORT_SECURITY: "strict-transport-security",
  HTTP2_HEADER_TE: "te",
  HTTP2_HEADER_TRANSFER_ENCODING: "transfer-encoding",
  HTTP2_HEADER_UPGRADE: "upgrade",
  HTTP2_HEADER_USER_AGENT: "user-agent",
  HTTP2_HEADER_VARY: "vary",
  HTTP2_HEADER_VIA: "via",
  HTTP2_HEADER_WWW_AUTHENTICATE: "www-authenticate",

  // HTTP methods
  HTTP2_METHOD_ACL: "ACL",
  HTTP2_METHOD_BIND: "BIND",
  HTTP2_METHOD_CHECKOUT: "CHECKOUT",
  HTTP2_METHOD_CONNECT: "CONNECT",
  HTTP2_METHOD_COPY: "COPY",
  HTTP2_METHOD_DELETE: "DELETE",
  HTTP2_METHOD_GET: "GET",
  HTTP2_METHOD_HEAD: "HEAD",
  HTTP2_METHOD_LINK: "LINK",
  HTTP2_METHOD_LOCK: "LOCK",
  HTTP2_METHOD_MERGE: "MERGE",
  HTTP2_METHOD_MKACTIVITY: "MKACTIVITY",
  HTTP2_METHOD_MKCALENDAR: "MKCALENDAR",
  HTTP2_METHOD_MKCOL: "MKCOL",
  HTTP2_METHOD_MOVE: "MOVE",
  HTTP2_METHOD_NOTIFY: "NOTIFY",
  HTTP2_METHOD_OPTIONS: "OPTIONS",
  HTTP2_METHOD_PATCH: "PATCH",
  HTTP2_METHOD_POST: "POST",
  HTTP2_METHOD_PROPFIND: "PROPFIND",
  HTTP2_METHOD_PROPPATCH: "PROPPATCH",
  HTTP2_METHOD_PURGE: "PURGE",
  HTTP2_METHOD_PUT: "PUT",
  HTTP2_METHOD_REBIND: "REBIND",
  HTTP2_METHOD_REPORT: "REPORT",
  HTTP2_METHOD_SEARCH: "SEARCH",
  HTTP2_METHOD_SUBSCRIBE: "SUBSCRIBE",
  HTTP2_METHOD_TRACE: "TRACE",
  HTTP2_METHOD_UNBIND: "UNBIND",
  HTTP2_METHOD_UNLINK: "UNLINK",
  HTTP2_METHOD_UNLOCK: "UNLOCK",
  HTTP2_METHOD_UNSUBSCRIBE: "UNSUBSCRIBE",

  // HTTP status codes
  HTTP2_STATUS_CONTINUE: 100,
  HTTP2_STATUS_SWITCHING_PROTOCOLS: 101,
  HTTP2_STATUS_PROCESSING: 102,
  HTTP2_STATUS_EARLY_HINTS: 103,
  HTTP2_STATUS_OK: 200,
  HTTP2_STATUS_CREATED: 201,
  HTTP2_STATUS_ACCEPTED: 202,
  HTTP2_STATUS_NON_AUTHORITATIVE_INFORMATION: 203,
  HTTP2_STATUS_NO_CONTENT: 204,
  HTTP2_STATUS_RESET_CONTENT: 205,
  HTTP2_STATUS_PARTIAL_CONTENT: 206,
  HTTP2_STATUS_MULTIPLE_CHOICES: 300,
  HTTP2_STATUS_MOVED_PERMANENTLY: 301,
  HTTP2_STATUS_FOUND: 302,
  HTTP2_STATUS_SEE_OTHER: 303,
  HTTP2_STATUS_NOT_MODIFIED: 304,
  HTTP2_STATUS_TEMPORARY_REDIRECT: 307,
  HTTP2_STATUS_PERMANENT_REDIRECT: 308,
  HTTP2_STATUS_BAD_REQUEST: 400,
  HTTP2_STATUS_UNAUTHORIZED: 401,
  HTTP2_STATUS_PAYMENT_REQUIRED: 402,
  HTTP2_STATUS_FORBIDDEN: 403,
  HTTP2_STATUS_NOT_FOUND: 404,
  HTTP2_STATUS_METHOD_NOT_ALLOWED: 405,
  HTTP2_STATUS_NOT_ACCEPTABLE: 406,
  HTTP2_STATUS_REQUEST_TIMEOUT: 408,
  HTTP2_STATUS_CONFLICT: 409,
  HTTP2_STATUS_GONE: 410,
  HTTP2_STATUS_LENGTH_REQUIRED: 411,
  HTTP2_STATUS_PRECONDITION_FAILED: 412,
  HTTP2_STATUS_PAYLOAD_TOO_LARGE: 413,
  HTTP2_STATUS_URI_TOO_LONG: 414,
  HTTP2_STATUS_UNSUPPORTED_MEDIA_TYPE: 415,
  HTTP2_STATUS_RANGE_NOT_SATISFIABLE: 416,
  HTTP2_STATUS_EXPECTATION_FAILED: 417,
  HTTP2_STATUS_TEAPOT: 418,
  HTTP2_STATUS_MISDIRECTED_REQUEST: 421,
  HTTP2_STATUS_UNPROCESSABLE_ENTITY: 422,
  HTTP2_STATUS_TOO_EARLY: 425,
  HTTP2_STATUS_UPGRADE_REQUIRED: 426,
  HTTP2_STATUS_PRECONDITION_REQUIRED: 428,
  HTTP2_STATUS_TOO_MANY_REQUESTS: 429,
  HTTP2_STATUS_REQUEST_HEADER_FIELDS_TOO_LARGE: 431,
  HTTP2_STATUS_UNAVAILABLE_FOR_LEGAL_REASONS: 451,
  HTTP2_STATUS_INTERNAL_SERVER_ERROR: 500,
  HTTP2_STATUS_NOT_IMPLEMENTED: 501,
  HTTP2_STATUS_BAD_GATEWAY: 502,
  HTTP2_STATUS_SERVICE_UNAVAILABLE: 503,
  HTTP2_STATUS_GATEWAY_TIMEOUT: 504,
  HTTP2_STATUS_HTTP_VERSION_NOT_SUPPORTED: 505,
};

// ---------------------------------------------------------------------------
// Multiplexed HTTP/2 Client Session and Stream
// ---------------------------------------------------------------------------

type __h2cWindows = {
  sizes: Map<i64, i64>;
  waiters: Map<i64, Channel<boolean>>;
};

type __h2cRespState = {
  ready: boolean;
  status: i64;
  headers: IncomingHttpHeaders;
  trailers: IncomingHttpHeaders;
  error: string;
  aborted: boolean;
};

type __h2cBodyState = {
  chunks: u8[][];
  closed: boolean;
  error: string;
  recvRoom: i64;
  recvOwed: i64;
};

type __h2cSendState = {
  chunks: u8[][];
  ended: boolean;
  closed: boolean;
};

type __h2cStreamState = shared<{
  id: i64;
  resp: Lock<__h2cRespState>;
  headDone: Channel<boolean>;
  body: Lock<__h2cBodyState>;
  bodyWake: Channel<boolean>;
  send: Lock<__h2cSendState>;
  sendWake: Channel<boolean>;
  closed: Atomic<i64>;
  remoteEnded: Atomic<i64>;
}>;

type __h2cSessionState = shared<{
  conn: TcpStream;
  maxHeaderListSize: i64;
  outQueue: Lock<u8[][]>;
  outWake: Channel<boolean>;
  writerStop: Atomic<i64>;
  writerDone: Channel<boolean>;
  stopper: AbortController;
  readStopper: AbortController;
  done: Channel<boolean>;
  closed: Atomic<i64>;
  destroyed: Atomic<i64>;
  nextStreamId: Atomic<i64>;
  maxFrameSize: Atomic<i64>;
  initialWindow: Atomic<i64>;
  streams: Lock<Map<i64, __h2cStreamState>>;
  windows: Lock<__h2cWindows>;
  pendingSenders: Lock<__h2cStreamState[]>;
  pendingSendersWake: Channel<boolean>;
  dispatcherDone: Channel<boolean>;
}>;

function __h2cEnqueue(session: Ref<__h2cSessionState>, frame: u8[]): void {
  session.outQueue.update((q) => {
    q.push(frame);
  });
  session.outWake.trySend(true);
}

function __h2cWakeAllWindows(session: Ref<__h2cSessionState>): void {
  const waiters = session.windows.update((w): Channel<boolean>[] => {
    let out: Channel<boolean>[] = [];
    for (const ch of w.waiters.values()) out.push(ch.clone());
    w.waiters.clear();
    return out;
  });
  for (const ch of waiters) ch.close();
}

function __h2cWakeWindow(session: Ref<__h2cSessionState>, id: i64): void {
  const ch = session.windows.update((w): Channel<boolean> | null => {
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

function __h2cForgetWindow(session: Ref<__h2cSessionState>, id: i64): void {
  const ch = session.windows.update((w): Channel<boolean> | null => {
    w.sizes.delete(id);
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

function __h2cFailStream(
  st: Ref<__h2cStreamState>,
  message: string,
  aborted: boolean,
): void {
  st.closed.store(1);
  st.send.update((s) => {
    s.closed = true;
    s.chunks = [];
  });
  st.sendWake.trySend(true);
  st.resp.update((r) => {
    if (!r.ready && r.error.length === 0 && !r.aborted) {
      r.error = message.clone();
      r.aborted = aborted;
    }
  });
  st.headDone.close();
  const endedRemotely = st.remoteEnded.load() !== 0;
  st.body.update((b) => {
    b.closed = true;
    if (!endedRemotely && b.error.length === 0) {
      b.error = message.clone();
    }
  });
  st.bodyWake.close();
}

function __h2cMaybeDrainClose(session: Ref<__h2cSessionState>): void {
  if (session.closed.load() === 0) return;
  const empty = session.streams.update((m): boolean => m.size === 0);
  if (empty) {
    session.readStopper.abort();
  }
}

async function __h2cWriter(session: __h2cSessionState): Promise<void> {
  let failed = false;
  while (true) {
    const batch = session.outQueue.update((q): u8[][] => {
      if (q.length === 0) return [];
      return q.splice(0);
    });
    if (batch.length === 0) {
      if (session.writerStop.load() !== 0 || failed) break;
      let gotWake = false;
      try {
        gotWake =
          (await session.outWake.receive(session.stopper.signal.clone())) !==
          null;
      } catch (_e) {}
      if (!gotWake) {
        // Channel closed or aborted; drain anything queued before stopping unless failed.
        if (failed || session.destroyed.load() !== 0) break;
        const tail = session.outQueue.update((q): u8[][] => q.splice(0));
        if (tail.length === 0) break;
        let combined: u8[] = [];
        for (const f of tail) Http1.append(combined, f);
        try {
          await session.conn.write(combined);
        } catch (_e) {}
        break;
      }
      continue;
    }
    if (failed) continue;
    let combined: u8[] = [];
    for (const f of batch) {
      if (combined.length > 0 && combined.length + f.length > 32768) {
        const piece = combined.splice(0);
        try {
          await session.conn.write(piece, session.stopper.signal.clone());
        } catch (_e) {
          failed = true;
          session.stopper.abort();
          session.readStopper.abort();
          session.conn.shutdown("both");
          break;
        }
      }
      Http1.append(combined, f);
    }
    if (!failed && combined.length > 0) {
      try {
        await session.conn.write(combined, session.stopper.signal.clone());
      } catch (_e) {
        failed = true;
        session.stopper.abort();
        session.readStopper.abort();
        session.conn.shutdown("both");
      }
    }
  }
  session.writerDone.close();
}

async function __h2cSendData(
  session: Ref<__h2cSessionState>,
  id: i64,
  payload: Ref<u8[]>,
  endStream: boolean,
): Promise<boolean> {
  const n = payload.length as i64;
  if (n === 0) {
    if (!endStream) return true;
    __h2cEnqueue(session, Http2.frame(0, 1, id, payload));
    return true;
  }
  let at: i64 = 0;
  while (at < n) {
    if (session.stopper.signal.aborted) return false;
    const most = session.maxFrameSize.load();
    const left = n - at;
    const want = left < most ? left : most;
    const step = session.windows.update(
      (w): { take: i64; wait: Channel<boolean> | null } => {
        const c = w.sizes.get(0);
        const s = w.sizes.get(id);
        if (c === null || s === null) return { take: -1, wait: null };
        let t = want;
        if (c < t) t = c;
        if (s < t) t = s;
        if (t > 0) {
          w.sizes.set(0, c - t);
          w.sizes.set(id, s - t);
          return { take: t, wait: null };
        }
        const ch = new Channel<boolean>(1);
        w.waiters.set(id, ch.clone());
        return { take: 0, wait: ch };
      },
    );
    if (step.take < 0) return false;
    if (step.take === 0) {
      const wait = step.wait!;
      try {
        await wait.receive(session.stopper.signal.clone());
      } catch (_e) {
        return false;
      }
      continue;
    }
    let chunk: u8[] = [];
    chunk.reserve(step.take);
    for (let i = at; i < at + step.take; i++) chunk.push(payload[i as usize]);
    at += step.take;
    const flags = endStream && at === n ? 1 : 0;
    __h2cEnqueue(session, Http2.frame(0, flags, id, chunk));
  }
  return true;
}

async function __h2cStreamSender(
  session: __h2cSessionState,
  st: __h2cStreamState,
): Promise<void> {
  const id = st.id;
  while (true) {
    if (session.stopper.signal.aborted || st.closed.load() !== 0) return;
    const snap = st.send.update(
      (s): { chunks: u8[][]; ended: boolean; closed: boolean } => {
        const out = s.chunks.splice(0);
        return { chunks: out, ended: s.ended, closed: s.closed };
      },
    );
    if (snap.closed) return;
    if (snap.chunks.length === 0) {
      if (snap.ended) {
        const empty: u8[] = [];
        await __h2cSendData(session, id, empty, true);
        return;
      }
      try {
        if (
          (await st.sendWake.receive(session.stopper.signal.clone())) === null
        )
          return;
      } catch (_e) {
        return;
      }
      continue;
    }
    for (let i: usize = 0; i < snap.chunks.length; i++) {
      const last = snap.ended && i + 1 === snap.chunks.length;
      const ok = await __h2cSendData(session, id, snap.chunks[i], last);
      if (!ok) return;
    }
    if (snap.ended) return;
  }
}

async function __h2cStreamDispatcher(session: __h2cSessionState): Promise<void> {
  while (true) {
    const batch = session.pendingSenders.update((q): __h2cStreamState[] =>
      q.splice(0),
    );
    for (const st of batch) {
      spawn(__h2cStreamSender(session.clone(), st.clone()));
    }
    if (session.writerStop.load() !== 0 || session.stopper.signal.aborted) {
      break;
    }
    try {
      if (
        (await session.pendingSendersWake.receive(
          session.stopper.signal.clone(),
        )) === null
      )
        break;
    } catch (_e) {
      break;
    }
  }
  session.dispatcherDone.close();
}

function __h2cFault(kind: i64, flags: i64, id: i64, length: i64): i64 {
  const single = kind === 4 || kind === 6 || kind === 7;
  if (single ? id !== 0 : id === 0 && (kind <= 3 || kind === 9)) return 1;
  if (kind === 2) return length === 5 ? 0 : 6;
  if (kind === 3 || kind === 8) return length === 4 ? 0 : 6;
  if (kind === 4) {
    const right = (flags & 1) !== 0 ? length === 0 : length % 6 === 0;
    return right ? 0 : 6;
  }
  if (kind === 6) return length === 8 ? 0 : 6;
  if (kind === 7) return length >= 8 ? 0 : 6;
  return 0;
}

function __h2cCost(kind: i64, flags: i64, payload: Ref<u8[]>): i64 {
  if (kind === 1) return 0;
  if (kind === 8) {
    if (payload.length >= 4 && (Http2.u32(payload, 0) & 2147483647) === 0)
      return 1;
    return 0;
  }
  if (kind === 3) return 20;
  if (kind !== 0 && kind !== 9) return 1;
  if ((flags & (kind === 0 ? 1 : 4)) !== 0) return 0;
  let size = payload.length as i64;
  if (kind === 0 && (flags & 8) !== 0 && size > 0)
    size -= 1 + (payload[0] as i64);
  return size > 0 ? 0 : 1;
}

function __h2cAppendHeader(
  map: Mut<IncomingHttpHeaders>,
  name: string,
  value: string,
): void {
  const prev = map[name];
  if (prev !== undefined && prev.length > 0) {
    map[name] = prev + ", " + value;
  } else {
    map[name] = value;
  }
}

async function __h2cReader(session: __h2cSessionState): Promise<void> {
  let buffer: u8[] = [];
  let hpack = new Http2Hpack();
  let paceSince = Date.now();
  let paceSpent: i64 = 0;
  let continuing: i64 = 0;
  let continuingEnds = false;
  let fragments: u8[] = [];
  let connOwed: i64 = 0;
  let failReason = "HTTP/2 session closed";

  const readSig = session.readStopper.signal;
  while (true) {
    if (readSig.aborted) break;
    const head = await __h2cFill(session.conn, buffer, 9, readSig);
    if (head !== 1) {
      if (head === 0) failReason = "HTTP/2 peer closed the connection";
      break;
    }
    const length = Http2.frameLength(buffer);
    if (length > 16384) {
      failReason = "server sent an HTTP/2 frame larger than 16 KiB";
      break;
    }
    const whole = await __h2cFill(session.conn, buffer, 9 + length, readSig);
    if (whole !== 1) {
      if (whole === 0) failReason = "HTTP/2 peer closed the connection";
      break;
    }
    const f = Http2.take(buffer);
    if (continuing !== 0 && (f.kind !== 9 || f.id !== continuing)) {
      failReason = "protocol error: expected CONTINUATION frame";
      break;
    }
    if (__h2cFault(f.kind, f.flags, f.id, length) !== 0 || f.kind === 5) {
      failReason = "protocol error: invalid HTTP/2 frame";
      break;
    }
    const frameCost = __h2cCost(f.kind, f.flags, f.payload);
    if (frameCost > 0) {
      const now = Date.now();
      if (now - paceSince > 10000) {
        paceSince = now;
        paceSpent = 0;
      }
      paceSpent += frameCost;
      if (paceSpent > 100000) {
        failReason = "peer exceeded HTTP/2 control frame rate limit";
        break;
      }
    }

    if (f.kind === 4) {
      // SETTINGS
      if ((f.flags & 1) !== 0) continue;
      let initial: i64 = -1;
      for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
        const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
        const value = Http2.u32(f.payload, i + 2);
        if (key === 4) {
          if (value > 2147483647) {
            failReason = "peer SETTINGS_INITIAL_WINDOW_SIZE overflow";
            initial = -2;
            break;
          }
          initial = value;
        } else if (key === 5 && value >= 16384 && value <= 16777215) {
          session.maxFrameSize.store(value < 65536 ? value : 65536);
        }
      }
      if (initial === -2) break;
      if (initial >= 0) {
        const delta = initial - session.initialWindow.exchange(initial);
        session.windows.update((w) => {
          for (const k of w.sizes.keys()) {
            if (k !== 0) w.sizes.set(k, w.sizes.get(k)! + delta);
          }
        });
        if (delta > 0) __h2cWakeAllWindows(session);
      }
      const ackPayload: u8[] = [];
      __h2cEnqueue(session, Http2.frame(4, 1, 0, ackPayload));
    } else if (f.kind === 6) {
      // PING
      if ((f.flags & 1) === 0) {
        __h2cEnqueue(session, Http2.frame(6, 1, 0, f.payload));
      }
    } else if (f.kind === 8) {
      // WINDOW_UPDATE
      const inc = Http2.u32(f.payload, 0) & 2147483647;
      if (inc === 0) {
        failReason = "protocol error: WINDOW_UPDATE increment of 0";
        break;
      }
      const id = f.id;
      const res = session.windows.update(
        (w): { overflow: boolean; existed: boolean } => {
          const cur = w.sizes.get(id);
          if (cur === null) return { overflow: false, existed: false };
          const next = cur + inc;
          if (next > 2147483647) return { overflow: true, existed: true };
          w.sizes.set(id, next);
          return { overflow: false, existed: true };
        },
      );
      if (res.overflow) {
        failReason = "peer WINDOW_UPDATE overflow";
        break;
      }
      if (inc > 0 && res.existed) {
        if (id === 0) __h2cWakeAllWindows(session);
        else __h2cWakeWindow(session, id);
      }
    } else if (f.kind === 7) {
      // GOAWAY
      const lastStreamId = Http2.u32(f.payload, 0) & 2147483647;
      const errCode = Http2.u32(f.payload, 4);
      session.closed.store(1);
      const refused = session.streams.update((m): __h2cStreamState[] => {
        let out: __h2cStreamState[] = [];
        let ids: i64[] = [];
        for (const [sid, st] of m.entries()) {
          if (sid > lastStreamId) {
            out.push(st.clone());
            ids.push(sid);
          }
        }
        for (const sid of ids) m.delete(sid);
        return out;
      });
      for (const st of refused) {
        __h2cForgetWindow(session, st.id);
        __h2cFailStream(
          st,
          "server sent GOAWAY (code " + String(errCode) + ")",
          false,
        );
      }
      const empty = session.streams.update((m): boolean => m.size === 0);
      if (empty) break;
    } else if (f.kind === 3) {
      // RST_STREAM
      const errCode = Http2.u32(f.payload, 0);
      const st = session.streams.update((m): __h2cStreamState | null => {
        const found = m.get(f.id);
        if (found !== null) m.delete(f.id);
        return found;
      });
      __h2cForgetWindow(session, f.id);
      if (st !== null) {
        __h2cFailStream(
          st,
          "stream reset by peer with HTTP/2 error " + String(errCode),
          false,
        );
      }
      __h2cMaybeDrainClose(session);
    } else if (f.kind === 1 || f.kind === 9) {
      // HEADERS or CONTINUATION
      const opening = f.kind === 1;
      const frag = opening
        ? Http2.unpadded(f.payload, f.flags, true)
        : f.payload;
      if (frag === null) {
        failReason = "malformed HEADERS frame";
        break;
      }
      if (opening) {
        continuing = f.id;
        continuingEnds = (f.flags & 1) !== 0;
        fragments = [];
      }
      Http1.append(fragments, frag);
      if ((fragments.length as i64) > session.maxHeaderListSize) {
        failReason = "response header block exceeded limit";
        break;
      }
      if ((f.flags & 4) === 0) continue;
      const sid = continuing;
      const ends = continuingEnds;
      continuing = 0;
      const decoded = hpack.decode(fragments.splice(0), 4096);
      if (decoded === null) {
        failReason = "invalid HPACK in response headers";
        break;
      }
      let listed: i64 = 0;
      for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
        listed += ((decoded[i].length + decoded[i + 1].length) as i64) + 32;
      }
      if (listed > session.maxHeaderListSize) {
        failReason = "response header list exceeded maxHeaderListSize";
        break;
      }
      const st = session.streams.update((m): __h2cStreamState | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (st === null) continue;
      const alreadyHeaded = st.resp.update((r): boolean => r.ready);
      if (alreadyHeaded) {
        // Trailers
        st.resp.update((r) => {
          for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
            if (!decoded[i].startsWith(":")) {
              __h2cAppendHeader(r.trailers, decoded[i], decoded[i + 1]);
            }
          }
        });
      } else {
        let code: i64 = -1;
        let hdrs: IncomingHttpHeaders = {};
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          const name = decoded[i];
          const val = decoded[i + 1];
          if (name === ":status") {
            code = Http1.digits(val);
          }
          __h2cAppendHeader(hdrs, name, val);
        }
        if (code >= 200) {
          st.resp.update((r) => {
            r.status = code;
            r.headers = hdrs;
            r.ready = true;
          });
          st.headDone.close();
        }
      }
      if (ends) {
        const headed = st.resp.update((r): boolean => r.ready);
        session.streams.update((m) => {
          m.delete(sid);
        });
        __h2cForgetWindow(session, sid);
        if (!headed) {
          __h2cFailStream(
            st,
            "HTTP/2 stream ended before response headers",
            false,
          );
        } else {
          st.remoteEnded.store(1);
          st.closed.store(1);
          st.body.update((b) => {
            b.closed = true;
          });
          st.bodyWake.close();
        }
        __h2cMaybeDrainClose(session);
      }
    } else if (f.kind === 0) {
      // DATA
      const sid = f.id;
      const ends = (f.flags & 1) !== 0;
      const piece = Http2.unpadded(f.payload, f.flags, false);
      if (piece === null) {
        failReason = "malformed DATA frame";
        break;
      }
      connOwed += length;
      if (connOwed >= 32768) {
        __h2cEnqueue(session, Http2.windowUpdate(0, connOwed));
        connOwed = 0;
      }
      const st = session.streams.update((m): __h2cStreamState | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (st !== null) {
        const hasBytes = piece.length > 0;
        const pushed = st.body.update(
          (b): { wake: boolean; flowErr: boolean } => {
            if (b.closed) return { wake: false, flowErr: false };
            b.recvRoom -= length;
            if (b.recvRoom < 0) {
              b.closed = true;
              return { wake: false, flowErr: true };
            }
            b.recvOwed += length;
            if (hasBytes) b.chunks.push(piece);
            if (ends) b.closed = true;
            return { wake: hasBytes || ends, flowErr: false };
          },
        );
        if (pushed.flowErr) {
          session.streams.update((m) => {
            m.delete(sid);
          });
          __h2cForgetWindow(session, sid);
          __h2cEnqueue(session, Http2.reset(sid, 3));
          __h2cFailStream(
            st,
            "peer exceeded HTTP/2 stream flow-control window",
            false,
          );
          __h2cMaybeDrainClose(session);
        } else if (ends) {
          const headed = st.resp.update((r): boolean => r.ready);
          session.streams.update((m) => {
            m.delete(sid);
          });
          __h2cForgetWindow(session, sid);
          if (!headed) {
            __h2cFailStream(
              st,
              "HTTP/2 stream ended before response headers",
              false,
            );
          } else {
            st.remoteEnded.store(1);
            st.closed.store(1);
            st.bodyWake.close();
          }
          __h2cMaybeDrainClose(session);
        } else if (pushed.wake) {
          st.bodyWake.trySend(true);
        }
      }
    }
  }

  // Tear down any remaining active streams so callers never hang.
  session.closed.store(1);
  const leftover = session.streams.update((m): __h2cStreamState[] => {
    let out: __h2cStreamState[] = [];
    for (const st of m.values()) out.push(st.clone());
    m.clear();
    return out;
  });
  const wasDestroyed = session.destroyed.load() !== 0;
  for (const st of leftover) {
    __h2cForgetWindow(session, st.id);
    __h2cFailStream(st, failReason, wasDestroyed);
  }
  __h2cWakeAllWindows(session);
  session.writerStop.store(1);
  session.outWake.close();
  session.pendingSendersWake.close();
  await session.writerDone.receive();
  session.stopper.abort();
  await session.dispatcherDone.receive();
  session.conn.shutdown("both");
  session.done.close();
}

async function __h2cFill(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
  need: i64,
  signal: Ref<AbortSignal>,
): Promise<i64> {
  while ((buffer.length as i64) < need) {
    try {
      const got = await conn.read(65536, signal.clone());
      if (got.length === 0) return 0;
      for (const b of got) buffer.push(b);
    } catch (_e) {
      return -1;
    }
  }
  return 1;
}

// A client HTTP/2 stream opened by ClientHttp2Session.request().
export class ClientHttp2Stream {
  readonly id: i64;
  #session: __h2cSessionState;
  #state: __h2cStreamState;

  constructor(session: __h2cSessionState, state: __h2cStreamState) {
    this.id = state.id;
    this.#session = session;
    this.#state = state;
  }

  get closed(): boolean {
    return this.#state.closed.load() !== 0;
  }

  // Queues a DATA chunk on the outgoing request stream; returns false once ended or closed.
  write(chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    const ok = this.#state.send.update((s): boolean => {
      if (s.ended || s.closed) return false;
      if (bytes.length > 0) s.chunks.push(bytes);
      return true;
    });
    if (ok) this.#state.sendWake.trySend(true);
    return ok;
  }

  // Ends the outgoing request stream, optionally writing a final DATA chunk first.
  end(chunk?: string | u8[]): void {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const changed = this.#state.send.update((s): boolean => {
      if (s.ended || s.closed) return false;
      if (bytes.length > 0) s.chunks.push(bytes);
      s.ended = true;
      return true;
    });
    if (changed) this.#state.sendWake.trySend(true);
  }

  // Resolves to the response status, headers and any trailers once response headers arrive.
  async response(): Promise<Http2Response> throws IoError | AbortError {
    await this.#state.headDone.receive();
    const got = this.#state.resp.update(
      (r): {
        ready: boolean;
        status: i64;
        headers: IncomingHttpHeaders;
        trailers: IncomingHttpHeaders;
        error: string;
        aborted: boolean;
      } => ({
        ready: r.ready,
        status: r.status,
        headers: r.headers.clone(),
        trailers: r.trailers.clone(),
        error: r.error.clone(),
        aborted: r.aborted,
      }),
    );
    if (got.ready) {
      return {
        status: got.status,
        headers: got.headers,
        trailers: got.trailers,
      };
    }
    if (got.aborted) throw new AbortError();
    throw new IoError(
      got.error.length > 0 ? got.error : "HTTP/2 stream closed",
    );
  }

  // Iterates over incoming response body DATA chunks as they arrive.
  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> throws IoError | AbortError {
    while (true) {
      const snap = this.#state.body.update(
        (b): {
          chunks: u8[][];
          closed: boolean;
          err: string;
          grant: i64;
        } => {
          const out = b.chunks.splice(0);
          let grant: i64 = 0;
          if (!b.closed && b.recvOwed >= 32768) {
            grant = b.recvOwed;
            b.recvRoom += grant;
            b.recvOwed = 0;
          }
          return {
            chunks: out,
            closed: b.closed,
            err: b.error.clone(),
            grant: grant,
          };
        },
      );
      if (snap.grant > 0 && this.#state.closed.load() === 0) {
        __h2cEnqueue(this.#session, Http2.windowUpdate(this.id, snap.grant));
      }
      for (const chunk of snap.chunks) {
        yield chunk.clone();
      }
      if (snap.closed) {
        if (snap.err.length > 0) throw new IoError(snap.err);
        break;
      }
      if (snap.chunks.length === 0) {
        const _w = await this.#state.bodyWake.receive();
      }
    }
  }

  // Reads the entire response body into a byte array.
  async bytes(): Promise<u8[]> throws IoError | AbortError {
    let out: u8[] = [];
    for await (const chunk of this) {
      for (const b of chunk) out.push(b);
    }
    return out;
  }

  // Reads the entire response body as UTF-8 text.
  async text(): Promise<string> throws IoError | AbortError {
    const data = await this.bytes();
    return new TextDecoder().decode(data);
  }

  // Resets and closes the stream; idempotent.
  close(code: i64 = 0): void {
    const first = this.#state.closed.exchange(1) === 0;
    if (!first) return;
    const removed = this.#session.streams.update((m): boolean =>
      m.delete(this.id),
    );
    __h2cForgetWindow(this.#session, this.id);
    if (removed) {
      __h2cEnqueue(this.#session, Http2.reset(this.id, code));
    }
    __h2cFailStream(this.#state, "stream closed", true);
    __h2cMaybeDrainClose(this.#session);
  }
}

// A persistent multiplexed HTTP/2 client connection.
export class ClientHttp2Session {
  #state: __h2cSessionState;
  #scheme: string;
  #authority: string;

  constructor(state: __h2cSessionState, scheme: string, authority: string) {
    this.#state = state;
    this.#scheme = scheme;
    this.#authority = authority;
  }

  get closed(): boolean {
    return this.#state.closed.load() !== 0;
  }

  get destroyed(): boolean {
    return this.#state.destroyed.load() !== 0;
  }

  // Opens a new multiplexed HTTP/2 stream on this session.
  request(
    headers?: Http2Headers,
    options?: ClientStreamOptions,
  ): ClientHttp2Stream throws IoError | TypeError {
    if (this.#state.closed.load() !== 0 || this.#state.destroyed.load() !== 0) {
      throw new IoError("HTTP/2 session is closed");
    }
    let method = "GET";
    let path = "/";
    let scheme = this.#scheme.clone();
    let authority = this.#authority.clone();
    let regularNames: string[] = [];
    let regularValues: string[] = [];
    let hasAccept = false;
    let hasUserAgent = false;

    if (headers !== null) {
      for (const [rawName, rawVal] of Object.entries(headers)) {
        const name = rawName.toLowerCase();
        let vals: string[] = [];
        if (typeof rawVal === "string") vals.push(rawVal);
        else vals.push(String(rawVal));

        if (name.startsWith(":")) {
          const v = vals.length > 0 ? vals[0] : "";
          if (Http1.hasBreak(v))
            throw new TypeError("Invalid header value for " + name);
          if (name === ":method") method = v;
          else if (name === ":path") path = v;
          else if (name === ":scheme") scheme = v;
          else if (name === ":authority") authority = v;
          else throw new TypeError("Unsupported pseudo-header: " + name);
        } else {
          if (!Http1.isToken(name))
            throw new TypeError("Invalid HTTP/2 header name: " + rawName);
          if (Http2.connectionField(name)) continue;
          if (name === "accept") hasAccept = true;
          if (name === "user-agent") hasUserAgent = true;
          for (const v of vals) {
            if (Http1.hasBreak(v))
              throw new TypeError("Invalid header value for " + rawName);
            if (name === "te" && v !== "trailers") continue;
            regularNames.push(name.clone());
            regularValues.push(v.clone());
          }
        }
      }
    }

    let block: u8[] = [];
    Http2.putField(block, ":method", method);
    Http2.putField(block, ":scheme", scheme);
    Http2.putField(block, ":authority", authority);
    Http2.putField(block, ":path", path);
    for (let i: usize = 0; i < regularNames.length; i++) {
      Http2.putField(block, regularNames[i], regularValues[i]);
    }
    if (!hasAccept) Http2.putField(block, "accept", "*/*");
    if (!hasUserAgent) Http2.putField(block, "user-agent", "fish");

    let endStream =
      method === "GET" ||
      method === "HEAD" ||
      method === "DELETE" ||
      method === "OPTIONS";
    if (options !== null && options.endStream !== null) {
      endStream = options.endStream!;
    }

    // Allocate stream ID, register stream, and enqueue HEADERS atomically so stream IDs hit
    // the wire in strictly increasing order even under concurrent request() calls.
    const created = this.#state.streams.update(
      (m): { ok: boolean; st: __h2cStreamState } => {
        if (
          this.#state.closed.load() !== 0 ||
          this.#state.destroyed.load() !== 0
        ) {
          return {
            ok: false,
            st: __h2cNewStreamState(0, true),
          };
        }
        const id = this.#state.nextStreamId.add(2);
        const st = __h2cNewStreamState(id, endStream);
        m.set(id, st.clone());
        const initWin = this.#state.initialWindow.load();
        this.#state.windows.update((w) => {
          w.sizes.set(id, initWin);
        });
        const frame = Http2.headers(
          id,
          block,
          endStream,
          this.#state.maxFrameSize.load(),
        );
        __h2cEnqueue(this.#state, frame);
        return { ok: true, st: st };
      },
    );

    if (!created.ok) {
      throw new IoError("HTTP/2 session is closed");
    }

    if (!endStream) {
      const toSend = created.st.clone();
      this.#state.pendingSenders.update((q) => {
        q.push(toSend.clone());
      });
      this.#state.pendingSendersWake.trySend(true);
    }

    return new ClientHttp2Stream(this.#state.clone(), created.st);
  }

  // Gracefully closes the session: sends GOAWAY, lets active streams finish, then closes the
  // underlying connection. Idempotent and deadlock-free.
  async close(): Promise<void> {
    if (this.#state.destroyed.load() !== 0) {
      await this.#state.done.receive();
      return;
    }
    const first = this.#state.closed.exchange(1) === 0;
    if (first) {
      __h2cEnqueue(this.#state, Http2.goaway(0, 0));
      __h2cMaybeDrainClose(this.#state);
    }
    await this.#state.done.receive();
  }

  // Immediately aborts the session and shuts down the connection; idempotent.
  destroy(): void {
    this.#state.closed.store(1);
    const first = this.#state.destroyed.exchange(1) === 0;
    if (!first) return;
    this.#state.writerStop.store(1);
    this.#state.readStopper.abort();
    this.#state.stopper.abort();
    this.#state.outWake.close();
    this.#state.pendingSendersWake.close();
    this.#state.conn.shutdown("both");
  }
}

function __h2cNewStreamState(id: i64, endStream: boolean): __h2cStreamState {
  return shared({
    id: id,
    resp: new Lock<__h2cRespState>({
      ready: false,
      status: 0,
      headers: {},
      trailers: {},
      error: "",
      aborted: false,
    }),
    headDone: new Channel<boolean>(1),
    body: new Lock<__h2cBodyState>({
      chunks: [],
      closed: false,
      error: "",
      recvRoom: 65535,
      recvOwed: 0,
    }),
    bodyWake: new Channel<boolean>(1),
    send: new Lock<__h2cSendState>({
      chunks: [],
      ended: endStream,
      closed: false,
    }),
    sendWake: new Channel<boolean>(1),
    closed: new Atomic(0),
    remoteEnded: new Atomic(0),
  });
}

// Connects to an HTTP/2 server (h2c cleartext for http://, TLS with ALPN h2 for https://).
export async function connect(
  authority: string | URL,
  options?: ClientSessionOptions,
): Promise<ClientHttp2Session> throws IoError | AbortError | TypeError {
  let u: URL;
  if (typeof authority === "string") {
    try {
      u = new URL(authority);
    } catch (_e) {
      throw new TypeError("Invalid HTTP/2 authority URL: " + authority);
    }
  } else {
    u = authority;
  }
  const secure = u.protocol === "https:";
  if (!secure && u.protocol !== "http:") {
    throw new TypeError(
      "HTTP/2 authority must use http: or https:, got " + u.protocol,
    );
  }
  const rawHost = u.hostname;
  const host =
    rawHost.startsWith("[") && rawHost.endsWith("]")
      ? rawHost.slice(1, (rawHost.length as i64) - 1)
      : rawHost;
  const port =
    u.port.length === 0
      ? secure
        ? 443
        : 80
      : (parseInt(u.port) ?? (secure ? 443 : 80));
  const signal =
    options !== null && options.signal !== null
      ? options.signal!.clone()
      : new AbortController().signal;
  const conn = await TcpStream.connect(host, port, signal.clone());
  if (secure) {
    const sni =
      options !== null && options.servername !== null
        ? options.servername!
        : host;
    const ca = options !== null && options.ca !== null ? options.ca! : "";
    try {
      const chosen = await __tlsClientOffering(
        conn,
        sni,
        ca,
        "h2",
        signal.clone(),
      );
      if (chosen !== "h2") {
        conn.shutdown("both");
        throw new IoError(
          "server at " +
            u.host +
            " did not negotiate HTTP/2 via ALPN (got '" +
            chosen +
            "')",
        );
      }
    } catch (e) {
      conn.shutdown("both");
      if (e instanceof AbortError) throw e;
      throw new IoError(e.message);
    }
  }

  const maxHeaderListSize =
    options !== null &&
    options.maxHeaderListSize !== null &&
    options.maxHeaderListSize! > 0
      ? options.maxHeaderListSize!
      : 65536;

  let sizes = new Map<i64, i64>();
  sizes.set(0, 65535);
  let opening = Http2.preface();
  const settingsPairs: i64[] = [2, 0, 6, maxHeaderListSize];
  for (const b of Http2.settings(settingsPairs)) opening.push(b);

  const state: __h2cSessionState = shared({
    conn: conn,
    maxHeaderListSize: maxHeaderListSize,
    outQueue: new Lock<u8[][]>([opening]),
    outWake: new Channel<boolean>(1),
    writerStop: new Atomic(0),
    writerDone: new Channel<boolean>(1),
    stopper: new AbortController(),
    readStopper: new AbortController(),
    done: new Channel<boolean>(1),
    closed: new Atomic(0),
    destroyed: new Atomic(0),
    // add(2) returns previous value, so starting at 1 yields 1, 3, 5, ...
    nextStreamId: new Atomic(1),
    maxFrameSize: new Atomic(16384),
    initialWindow: new Atomic(65535),
    streams: new Lock<Map<i64, __h2cStreamState>>(new Map()),
    windows: new Lock<__h2cWindows>({
      sizes: sizes,
      waiters: new Map<i64, Channel<boolean>>(),
    }),
    pendingSenders: new Lock<__h2cStreamState[]>([]),
    pendingSendersWake: new Channel<boolean>(1),
    dispatcherDone: new Channel<boolean>(1),
  });

  state.outWake.trySend(true);
  spawn(__h2cWriter(state.clone()));
  spawn(__h2cStreamDispatcher(state.clone()));
  spawn(__h2cReader(state.clone()));

  const authorityHost = u.host;
  return new ClientHttp2Session(
    state,
    secure ? "https" : "http",
    authorityHost,
  );
}

// ---------------------------------------------------------------------------
// HTTP/2 Server, Request, Response, and ServerHttp2Stream (over std serve)
// ---------------------------------------------------------------------------

type __h2sStreamBox = shared<{
  stream: Lock<ReadableStream<u8[]>[]>;
}>;

type __h2sReply = {
  status: i64;
  names: string[];
  values: string[][];
  body: u8[];
  headersSent: boolean;
  ended: boolean;
};

type __h2sState = shared<{
  reply: Lock<__h2sReply>;
  done: Channel<boolean>;
}>;

type __h2sLive = shared<{
  handler: Lock<Http2RequestHandler[]>;
  stopper: AbortController;
  port: Atomic<i64>;
  host: Lock<string[]>;
  listening: Atomic<i64>;
}>;

function __h2sSetHeader(
  r: Mut<__h2sReply>,
  name: string,
  values: string[],
): void {
  const key = name.toLowerCase();
  for (let i: usize = 0; i < r.names.length; i++) {
    if (r.names[i].toLowerCase() === key) {
      r.names[i] = key;
      r.values[i] = values;
      return;
    }
  }
  r.names.push(key);
  r.values.push(values);
}

// Server-side HTTP/2 stream handle exposed on Http2ServerRequest.stream and
// Http2ServerResponse.stream.
export class ServerHttp2Stream {
  #state: __h2sState;

  constructor(state: __h2sState) {
    this.#state = state;
  }

  get headersSent(): boolean {
    return this.#state.reply.update((r): boolean => r.headersSent);
  }

  get closed(): boolean {
    return this.#state.reply.update((r): boolean => r.ended);
  }

  // Sets response status (from :status, defaulting to 200) and headers.
  respond(
    headers?: Http2Headers,
    options?: { endStream?: boolean },
  ): void {
    let status: i64 = -1;
    let given: [string, string[]][] = [];
    if (headers !== null) {
      for (const [k, v] of Object.entries(headers)) {
        const lower = k.toLowerCase();
        if (lower === ":status") {
          status =
            typeof v === "number"
              ? v
              : typeof v === "string"
                ? (parseInt(v) ?? 200)
                : 200;
        } else if (!lower.startsWith(":")) {
          let vals: string[] = [];
          if (typeof v === "string") vals.push(v);
          else vals.push(String(v));
          given.push([lower, vals]);
        }
      }
    }
    const endNow =
      options !== null && options.endStream !== null && options.endStream!;
    const finished = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      if (status >= 100) r.status = status;
      for (const pair of given) {
        __h2sSetHeader(r, pair[0].clone(), pair[1].clone());
      }
      r.headersSent = true;
      if (endNow) {
        r.ended = true;
        return true;
      }
      return false;
    });
    if (finished) this.#state.done.close();
  }

  write(chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    return this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      r.headersSent = true;
      for (const b of bytes) r.body.push(b);
      return true;
    });
  }

  end(chunk?: string | u8[]): void {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      r.headersSent = true;
      for (const b of bytes) r.body.push(b);
      r.ended = true;
      return true;
    });
    if (first) this.#state.done.close();
  }
}

export class Http2ServerRequest {
  readonly method: string;
  readonly url: string;
  readonly headers: IncomingHttpHeaders;
  readonly rawHeaders: string[];
  readonly httpVersion: string;
  readonly authority: string;
  readonly scheme: string;
  readonly stream: ServerHttp2Stream;
  #body: __h2sStreamBox;

  constructor(
    method: string,
    url: string,
    headers: IncomingHttpHeaders,
    rawHeaders: string[],
    authority: string,
    scheme: string,
    stream: ServerHttp2Stream,
    body: ReadableStream<u8[]> | null,
  ) {
    this.method = method;
    this.url = url;
    this.headers = headers;
    this.rawHeaders = rawHeaders;
    this.httpVersion = "2.0";
    this.authority = authority;
    this.scheme = scheme;
    this.stream = stream;
    let list: ReadableStream<u8[]>[] = [];
    if (body !== null) list.push(body);
    this.#body = shared({ stream: new Lock<ReadableStream<u8[]>[]>(list) });
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> {
    const stream = this.#body.stream.update((s) => s.pop());
    if (stream === null) return;
    for await (const chunk of stream) {
      yield chunk;
    }
  }

  async bytes(): Promise<u8[]> {
    const stream = this.#body.stream.update((s) => s.pop());
    if (stream === null) return [];
    let out: u8[] = [];
    for await (const chunk of stream) {
      for (const b of chunk) out.push(b);
    }
    return out;
  }

  async text(): Promise<string> {
    const data = await this.bytes();
    return new TextDecoder().decode(data);
  }
}

export class Http2ServerResponse {
  readonly stream: ServerHttp2Stream;
  #state: __h2sState;

  constructor(state: __h2sState) {
    this.#state = state.clone();
    this.stream = new ServerHttp2Stream(state);
  }

  get statusCode(): i64 {
    return this.#state.reply.update((r): i64 => r.status);
  }

  set statusCode(code: i64) {
    this.#state.reply.update((r) => {
      if (!r.ended) r.status = code;
    });
  }

  get headersSent(): boolean {
    return this.#state.reply.update((r): boolean => r.headersSent);
  }

  get writableEnded(): boolean {
    return this.#state.reply.update((r): boolean => r.ended);
  }

  setHeader(name: string, value: string | i64 | string[]): void {
    let vals: string[] = [];
    if (typeof value === "string") vals.push(value);
    else if (Array.isArray(value)) vals = value;
    else vals.push(String(value));
    this.#state.reply.update((r) => {
      if (!r.ended) __h2sSetHeader(r, name.clone(), vals.clone());
    });
  }

  getHeader(name: string): string | null {
    const key = name.toLowerCase();
    return this.#state.reply.update((r): string | null => {
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) {
          return r.values[i].join(", ");
        }
      }
      return null;
    });
  }

  removeHeader(name: string): void {
    const key = name.toLowerCase();
    this.#state.reply.update((r) => {
      if (r.ended) return;
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) {
          r.names.splice(i as i64, 1);
          r.values.splice(i as i64, 1);
          return;
        }
      }
    });
  }

  writeHead(statusCode: i64, headers?: Http2Headers): void {
    let given: [string, string[]][] = [];
    if (headers !== null) {
      for (const [k, v] of Object.entries(headers)) {
        const lower = k.toLowerCase();
        if (lower.startsWith(":")) continue;
        let vals: string[] = [];
        if (typeof v === "string") vals.push(v);
        else vals.push(String(v));
        given.push([lower, vals]);
      }
    }
    this.#state.reply.update((r) => {
      if (r.ended) return;
      r.status = statusCode;
      for (const pair of given) {
        __h2sSetHeader(r, pair[0].clone(), pair[1].clone());
      }
      r.headersSent = true;
    });
  }

  write(chunk: string | u8[]): boolean {
    return this.stream.write(chunk);
  }

  end(chunk?: string | u8[]): void {
    this.stream.end(chunk);
  }
}

export class Http2Server {
  #options: ServerOptions;
  #tls: { cert: string; key: string } | null;
  #live: __h2sLive;

  constructor(
    options: ServerOptions,
    handler?: Http2RequestHandler,
    tls?: { cert: string; key: string },
  ) {
    let list: Http2RequestHandler[] = [];
    if (handler !== null) list.push(handler);
    this.#options = options;
    this.#tls = tls !== null ? tls : null;
    this.#live = shared({
      handler: new Lock<Http2RequestHandler[]>(list),
      stopper: new AbortController(),
      port: new Atomic(0),
      host: new Lock<string[]>([]),
      listening: new Atomic(0),
    });
  }

  get listening(): boolean {
    return this.#live.listening.load() !== 0;
  }

  // Sets or replaces the request handler before listen().
  onRequest(handler: Http2RequestHandler): void {
    this.#live.handler.update((list) => {
      list.splice(0);
      list.push(handler);
    });
  }

  // Serves HTTP/2 (h2c or h2 over TLS when created with createSecureServer) until close(),
  // options.signal, or SIGINT/SIGTERM.
  async listen(
    port: i64 | ServerListenOptions,
    callback?: (address: AddressInfo) => void,
  ): Promise<void> throws IoError {
    let opts: ServerListenOptions = {};
    if (typeof port === "number") opts.port = port;
    else opts = port;
    const host = opts.host ?? "0.0.0.0";
    const live = this.#live.clone();
    live.host.update((h) => {
      h.pop();
      h.push(host.clone());
    });
    const told = live.clone();
    const ready = callback;
    const handler = this.#live.handler.update((list): Http2RequestHandler => {
      if (list.length > 0) return list[0].clone();
      return async (_req: Http2ServerRequest, res: Http2ServerResponse) => {
        res.writeHead(404);
        res.end();
      };
    });
    const stop = AbortSignal.any([
      opts.signal ?? shutdown(),
      live.stopper.signal,
    ]);
    let serveOpts: ServeOptions = {
      port: opts.port ?? 0,
      hostname: host.clone(),
      signal: stop,
      onListen: (info: ServeInfo) => {
        told.port.store(info.port);
        told.listening.store(1);
        if (ready !== null) {
          ready({
            address: host.clone(),
            family: host.includes(":") ? "IPv6" : "IPv4",
            port: info.port,
          });
        }
      },
    };
    if (this.#tls !== null) {
      serveOpts.tls = {
        cert: this.#tls!.cert.clone(),
        key: this.#tls!.key.clone(),
      };
    }
    if (this.#options.maxHeaderSize !== null) {
      serveOpts.maxHeaderSize = this.#options.maxHeaderSize!;
    }
    if (this.#options.maxBodySize !== null) {
      serveOpts.maxBodySize = this.#options.maxBodySize!;
    }
    if (this.#options.idleTimeout !== null) {
      serveOpts.idleTimeout = this.#options.idleTimeout!;
    }
    const server = await serve(serveOpts, async (req: Request) => {
      return await __h2sAnswer(handler.clone(), req);
    });
    await server.finished;
    live.listening.store(0);
    live.port.store(0);
  }

  // Stops accepting new connections and drains in-flight streams; idempotent and deadlock-free.
  close(): void {
    this.#live.stopper.abort();
  }

  // Returns the bound address once listening; port is 0 before then.
  address(): AddressInfo {
    const host = this.#live.host.update((h): string =>
      h.length === 0 ? "0.0.0.0" : h[0].clone(),
    );
    return {
      address: host.clone(),
      family: host.includes(":") ? "IPv6" : "IPv4",
      port: this.#live.port.load(),
    };
  }
}

async function __h2sAnswer(
  handler: Http2RequestHandler,
  req: Request,
): Promise<Response> {
  const schemeEnd = req.url.indexOf("://");
  const scheme = schemeEnd < 0 ? "http" : req.url.slice(0, schemeEnd);
  const afterScheme = schemeEnd < 0 ? 0 : schemeEnd + 3;
  const slash = req.url.indexOf("/", afterScheme);
  const authority =
    slash < 0 ? req.url.slice(afterScheme) : req.url.slice(afterScheme, slash);
  const path = slash < 0 ? "/" : req.url.slice(slash);

  let headers: IncomingHttpHeaders = {};
  let rawHeaders: string[] = [];
  headers[":method"] = req.method.clone();
  headers[":path"] = path.clone();
  headers[":scheme"] = scheme.clone();
  headers[":authority"] = authority.clone();
  req.headers.forEach((value, name) => {
    rawHeaders.push(name.clone());
    rawHeaders.push(value.clone());
  });
  for (const name of req.headers.names) {
    headers[name.clone()] = req.headers.get(name) ?? "";
  }

  const done = new Channel<boolean>(1);
  const state: __h2sState = shared({
    reply: new Lock<__h2sReply>({
      status: 200,
      names: [],
      values: [],
      body: [],
      headersSent: false,
      ended: false,
    }),
    done: done.clone(),
  });
  const serverReq = new Http2ServerRequest(
    req.method.clone(),
    path,
    headers,
    rawHeaders,
    authority,
    scheme,
    new ServerHttp2Stream(state.clone()),
    req.body,
  );
  const serverRes = new Http2ServerResponse(state.clone());
  await handler(serverReq, serverRes);
  await done.receive();
  return state.reply.update((r): Response => {
    let out = new Headers();
    for (let i: usize = 0; i < r.names.length; i++) {
      for (const v of r.values[i]) {
        out.append(r.names[i].clone(), v.clone());
      }
    }
    return new Response(r.body.clone(), { status: r.status, headers: out });
  });
}

// Creates a cleartext HTTP/2 (h2c) server.
export function createServer(
  optionsOrHandler?: ServerOptions | Http2RequestHandler,
  handler?: Http2RequestHandler,
): Http2Server {
  if (typeof optionsOrHandler === "function") {
    return new Http2Server({}, optionsOrHandler);
  }
  return new Http2Server(optionsOrHandler ?? {}, handler);
}

// Creates an HTTPS HTTP/2 (h2 via TLS ALPN) server.
export function createSecureServer(
  options: SecureServerOptions,
  handler?: Http2RequestHandler,
): Http2Server throws TypeError {
  if (options.cert.length === 0 || options.key.length === 0) {
    throw new TypeError("createSecureServer requires non-empty cert and key");
  }
  return new Http2Server(
    {
      maxHeaderSize: options.maxHeaderSize,
      maxBodySize: options.maxBodySize,
      idleTimeout: options.idleTimeout,
    },
    handler,
    { cert: options.cert, key: options.key },
  );
}
