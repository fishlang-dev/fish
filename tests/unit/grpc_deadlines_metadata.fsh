// Unit tests for std:grpc deadlines, cancellation, and metadata:
// grpc-timeout wire formatting & parsing (n, u, m, S, M, H, overflow bounds),
// metadata header name/value validation (CRLF / injection / reserved headers),
// client options ({ timeout, signal, metadata }), default client timeout & per-call override,
// calls without options and legacy @service interfaces without GrpcContext,
// server GrpcContext (incoming metadata, deadline/remainingMs, cancellation signal,
// response headers and trailers), DEADLINE_EXCEEDED and CANCELLED statuses,
// all verified under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { fishc, read, removed, root, scratch, write } from "./support.fsh";

const GRPC_TEST_SHIM = `
type GrpcTrailerBox = { fields: Lock<Headers[]> };

async function grpcTlsStub(
  _conn: Ref<TcpStream>,
  _host: string,
  _ca: string,
  _alpn: string,
  _signal: AbortSignal,
): Promise<string> throws IoError | AbortError {
  return "";
}

type GrpcH2Event = {
  kind: i64;
  status: i64;
  headers: Headers;
  data: u8[];
};

async function* grpcH2Stream(
  conn: TcpStream,
  scheme: string,
  method: string,
  authority: string,
  path: string,
  headers: Headers,
  body: u8[],
  signal: AbortSignal,
): AsyncGenerator<GrpcH2Event> throws IoError | AbortError {
  let block: u8[] = [];
  Http2.putField(block, ":method", method);
  Http2.putField(block, ":scheme", scheme);
  Http2.putField(block, ":authority", authority);
  Http2.putField(block, ":path", path);
  for (const [name, value] of headers.entries()) {
    if (!Http1.isToken(name) || Http1.hasBreak(value))
      throw new IoError("invalid header: " + name);
    const te = name === "te" && value !== "trailers";
    if (!Http2.connectionField(name) && name !== "content-length" && !te)
      Http2.putField(block, name, value);
  }
  if (!headers.has("accept")) Http2.putField(block, "accept", "*/*");
  if (!headers.has("user-agent")) Http2.putField(block, "user-agent", "fish");
  const size = body.length as i64;
  if (size > 0 || method === "POST")
    Http2.putField(block, "content-length", String(size));
  let opening = Http2.preface();
  const settings: i64[] = [2, 0, 6, 65536];
  for (const b of Http2.settings(settings)) opening.push(b);
  for (const b of Http2.headers(1, block, size === 0, 16384)) opening.push(b);
  await conn.write(opening, signal.clone());
  let sendConnection: i64 = 65535;
  let sendStream: i64 = 65535;
  let frameMost: i64 = 16384;
  let initial: i64 = 65535;
  let sent: i64 = 0;
  let hpack = new Http2Hpack(65536);
  let buffer: u8[] = [];
  let fragments: u8[] = [];
  let continuing = false;
  let ends = false;
  let status: i64 = 0;
  while (true) {
    while (sent < size && sendConnection > 0 && sendStream > 0) {
      let take = size - sent;
      if (take > frameMost) take = frameMost;
      if (take > sendConnection) take = sendConnection;
      if (take > sendStream) take = sendStream;
      let chunk: u8[] = [];
      for (let i = sent; i < sent + take; i++) chunk.push(body[i as usize]);
      sent += take;
      sendConnection -= take;
      sendStream -= take;
      await conn.write(
        Http2.frame(0, sent === size ? 1 : 0, 1, chunk),
        signal.clone(),
      );
    }
    await Http2.more(conn, buffer, 9, signal);
    const length = Http2.frameLength(buffer);
    await Http2.more(conn, buffer, 9 + length, signal);
    const f = Http2.take(buffer);
    const headed = f.kind === 1 || f.kind === 9;
    if (f.kind === 4) {
      if ((f.flags & 1) !== 0) continue;
      for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
        const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
        const value = Http2.u32(f.payload, i + 2);
        if (key === 4) {
          sendStream += value - initial;
          initial = value;
        } else if (key === 5 && value >= 16384 && value <= 16777215)
          frameMost = value;
      }
      await conn.write(Http2.frame(4, 1, 0, []), signal.clone());
    } else if (f.kind === 6) {
      if ((f.flags & 1) === 0)
        await conn.write(Http2.frame(6, 1, 0, f.payload), signal.clone());
    } else if (f.kind === 8) {
      const n = Http2.u32(f.payload, 0) & 2147483647;
      if (f.id === 0) sendConnection += n;
      else if (f.id === 1) sendStream += n;
    } else if (f.kind === 7) {
      if ((Http2.u32(f.payload, 0) & 2147483647) < 1)
        throw new IoError("server sent GOAWAY");
    } else if (f.kind === 3 && f.id === 1) {
      throw new IoError("server sent RST_STREAM");
    } else if (headed) {
      const fragment =
        f.kind === 1 ? Http2.unpadded(f.payload, f.flags, true) : f.payload;
      if (fragment === null) throw new IoError("malformed HEADERS");
      Http1.append(fragments, fragment);
      if (f.kind === 1) ends = (f.flags & 1) !== 0;
      continuing = (f.flags & 4) === 0;
      if (continuing) continue;
      const decoded = hpack.decode(fragments.splice(0), 4096);
      if (decoded === null) throw new IoError("invalid HPACK");
      if (status >= 200) {
        let trailers = new Headers();
        for (let i: usize = 0; i + 1 < decoded.length; i += 2)
          trailers.append(decoded[i], decoded[i + 1]);
        yield { kind: 3, status: 0, headers: trailers, data: [] };
      } else {
        let given = new Headers();
        let code: i64 = -1;
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          if (decoded[i] === ":status") code = Http1.digits(decoded[i + 1]);
          else if (!decoded[i].startsWith(":"))
            given.append(decoded[i], decoded[i + 1]);
        }
        status = code;
        yield { kind: 1, status: code, headers: given, data: [] };
      }
      if (ends) break;
    } else if (f.kind === 0 && f.id === 1) {
      const piece = Http2.unpadded(f.payload, f.flags, false);
      if (piece === null) throw new IoError("malformed DATA");
      if (piece.length > 0)
        yield { kind: 2, status: 0, headers: new Headers(), data: piece };
      if ((f.flags & 1) !== 0) break;
      if (length > 0) {
        let update = Http2.windowUpdate(0, length);
        for (const b of Http2.windowUpdate(1, length)) update.push(b);
        await conn.write(update, signal.clone());
      }
    }
  }
}

type GrpcBoxRegistry = {
  nextId: Atomic<i64>;
  boxes: Lock<Map<string, shared<GrpcTrailerBox>>>;
};

const __grpcBoxReg = shared<GrpcBoxRegistry>({
  nextId: new Atomic(1),
  boxes: new Lock(new Map<string, shared<GrpcTrailerBox>>()),
});

function grpcAttachTrailers(res: Mut<Response>, box: shared<GrpcTrailerBox>) {
  const id = String(__grpcBoxReg.nextId.add(1));
  res.headers.set("x-grpc-test-box", id);
  __grpcBoxReg.boxes.update((m) => {
    m.set(id, box);
  });
}

function grpcTakeTrailers(headers: Mut<Headers>): shared<GrpcTrailerBox> | null {
  const id = headers.get("x-grpc-test-box");
  if (id === null) return null;
  headers.delete("x-grpc-test-box");
  return __grpcBoxReg.boxes.update((m) => {
    const got = m.get(id);
    m.delete(id);
    return got;
  });
}

async function grpcHandleH2Conn(
  conn: TcpStream,
  handler: ServeHandler,
  stop: AbortSignal,
): Promise<void> {
  const streamCtrl = new AbortController();
  const connSignal = AbortSignal.any([stop.clone(), streamCtrl.signal]);
  try {
    let buffer: u8[] = [];
    await Http2.more(conn, buffer, 24, connSignal);
    buffer = buffer.splice(24);
    const settings: i64[] = [];
    await conn.write(Http2.settings(settings), connSignal.clone());
    let hpack = new Http2Hpack(65536);
    let method = "POST";
    let path = "/";
    let reqHeaders = new Headers();
    let reqBody: u8[] = [];
    let gotHeaders = false;
    let ended = false;
    while (!ended) {
      await Http2.more(conn, buffer, 9, connSignal);
      const length = Http2.frameLength(buffer);
      await Http2.more(conn, buffer, 9 + length, connSignal);
      const f = Http2.take(buffer);
      if (f.kind === 4) {
        if ((f.flags & 1) === 0)
          await conn.write(Http2.frame(4, 1, 0, []), connSignal.clone());
      } else if (f.kind === 1 && f.id === 1) {
        const frag = Http2.unpadded(f.payload, f.flags, true);
        if (frag === null) return;
        const decoded = hpack.decode(frag, 4096);
        if (decoded === null) return;
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          if (decoded[i] === ":method") method = decoded[i + 1];
          else if (decoded[i] === ":path") path = decoded[i + 1];
          else if (!decoded[i].startsWith(":"))
            reqHeaders.append(decoded[i], decoded[i + 1]);
        }
        gotHeaders = true;
        if ((f.flags & 1) !== 0) ended = true;
      } else if (f.kind === 0 && f.id === 1) {
        const piece = Http2.unpadded(f.payload, f.flags, false);
        if (piece !== null) for (const b of piece) reqBody.push(b);
        if ((f.flags & 1) !== 0) ended = true;
      } else if (f.kind === 3 && f.id === 1) {
        streamCtrl.abort();
        return;
      }
    }
    if (!gotHeaders) return;
    // Watch for client disconnect / RST_STREAM while handler runs.
    const watchDone = new AbortController();
    const watchDoneSig = watchDone.signal;
    const watchSig = AbortSignal.any([stop.clone(), watchDoneSig.clone()]);
    const watchConn = conn.clone();
    const watchCtrl = streamCtrl.clone();
    const watcher = spawn(async () => {
      try {
        let wb: u8[] = [];
        while (!watchSig.aborted) {
          const got = await watchConn.read(1024, watchSig.clone());
          if (got.length === 0) {
            watchCtrl.abort();
            return;
          }
          for (const b of got) wb.push(b);
          if (wb.length >= 9) {
            const kind = wb[3];
            if (kind === 3) {
              watchCtrl.abort();
              return;
            }
          }
        }
      } catch (e) {
        if (!watchDoneSig.aborted) watchCtrl.abort();
      }
    });
    const req = new Request("http://127.0.0.1" + path, {
      method: method,
      headers: reqHeaders,
      body: reqBody,
      signal: streamCtrl.signal,
    });
    let res = await handler(req);
    const box = grpcTakeTrailers(res.headers);
    let hblock: u8[] = [];
    Http2.putStatus(hblock, res.status);
    for (const [k, v] of res.headers.entries())
      Http2.putField(hblock, k, v);
    const bodyStream = res.body;
    if (bodyStream !== null) {
      await conn.write(Http2.headers(1, hblock, false, 16384), connSignal.clone());
      for await (const chunk of bodyStream) {
        if (connSignal.aborted) break;
        if (chunk.length > 0)
          await conn.write(Http2.frame(0, 0, 1, chunk), connSignal.clone());
      }
      if (!connSignal.aborted) {
        const tr = box !== null
          ? box.fields.update((f) => (f.length > 0 ? f[0].clone() : null))
          : null;
        if (tr !== null) {
          let tblock: u8[] = [];
          for (const [k, v] of tr.entries())
            Http2.putField(tblock, k, v);
          await conn.write(Http2.headers(1, tblock, true, 16384), connSignal.clone());
        } else {
          await conn.write(Http2.frame(0, 1, 1, []), connSignal.clone());
        }
      }
    } else {
      const b = await res.bytes();
      await conn.write(Http2.headers(1, hblock, b.length === 0, 16384), connSignal.clone());
      if (b.length > 0)
        await conn.write(Http2.frame(0, 1, 1, b), connSignal.clone());
    }
    watchDone.abort();
    await watcher;
  } catch (e) {
    streamCtrl.abort();
  }
}

export async function serveGrpcTest(
  handler: ServeHandler,
  stop: AbortSignal,
  portOut: shared<{ port: Atomic<i64> }>,
): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  portOut.port.store(listener.port);
  const active = shared({ n: new Atomic(0) });
  while (!stop.aborted) {
    try {
      const conn = await listener.accept(stop.clone());
      const h = handler.clone();
      const s = stop.clone();
      const a = active.clone();
      a.n.add(1);
      spawn(async () => {
        await grpcHandleH2Conn(conn, h, s);
        a.n.sub(1);
      });
    } catch (e) {
      break;
    }
  }
  while (active.n.load() > 0) await sleep(5);
}
`;

function writeGrpcModule(dir: string): void {
  let src = read(join(root(), "src/std/modules/grpc.fsh"));
  src = src
    .replaceAll("__tlsClientOffering", "grpcTlsStub")
    .replaceAll("__h2ExchangeStream", "grpcH2Stream")
    .replaceAll("__trailerBox", "GrpcTrailerBox")
    .replaceAll("res.__trailersFrom(box);", "grpcAttachTrailers(res, box);");
  write(join(dir, "grpc_mod.fsh"), src + "\n" + GRPC_TEST_SHIM);
}

function runUnderLeaks(dir: string, name: string, source: string): void {
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "grpc-deadlines-metadata-test"\nversion = "0.1.0"\n`,
  );
  const file = join(dir, name);
  const bin = join(dir, "runner");
  write(file, source);
  const built = fishc(dir, ["build", "--leaks", file, "-o", bin]);
  if (built.code !== 0) {
    assert(
      false,
      `${name} failed to build (exit ${built.code}):\nstdout:\n${built.out}\nstderr:\n${built.err}`,
    );
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", bin], { cwd: dir });
  const decoder = new TextDecoder();
  const out = decoder.decode(run.stdout);
  const err = decoder.decode(run.stderr);
  if (run.status !== 0 || err.length > 0) {
    assert(
      false,
      `${name} failed under FISH_LEAKS=1 (exit ${run.status ?? -1}):\nstdout:\n${out}\nstderr:\n${err}`,
    );
  }
}

test("gRPC deadlines, cancellation, and metadata end-to-end under FISH_LEAKS=1", () => {
  const dir = scratch("fish-grpc-deadlines-metadata-");
  try {
    writeGrpcModule(dir);
    runUnderLeaks(
      dir,
      "suite.fsh",
      `import {
  message,
  service,
  GrpcContext,
  GrpcError,
  GrpcServer,
  GrpcStatus,
  grpcFormatTimeout,
  grpcParseTimeout,
  grpcValidHeaderName,
  grpcValidHeaderValue,
  grpcValidateMetadata,
  serveGrpcTest,
} from "./grpc_mod.fsh";

@message class PingReq {
  text: string = "";
  delayMs: i64 = 0;
  count: i64 = 0;
}

@message class PingReply {
  text: string = "";
  hadDeadline: boolean = false;
  remainingMs: i64 = -1;
}

// Legacy service interface without GrpcContext: must continue compiling and working unchanged.
@service("test.Legacy")
interface Legacy {
  echo(req: PingReq): Promise<PingReply>;
}

class LegacyImpl {
  async echo(req: PingReq): Promise<PingReply> {
    if (req.delayMs > 0) await sleep(req.delayMs);
    let r = new PingReply();
    r.text = "legacy:" + req.text;
    return r;
  }
}

// Context-aware service interface reading metadata, deadline, and cancellation signal.
@service("test.Echo")
interface Echo {
  ping(req: PingReq, ctx: GrpcContext): Promise<PingReply | GrpcError>;
  slowWork(req: PingReq, ctx: GrpcContext): Promise<PingReply | GrpcError>;
  streamTicks(
    req: PingReq,
    ctx: GrpcContext,
  ): AsyncGenerator<PingReply | GrpcError>;
}

type ServerProbe = {
  stoppedByDeadline: Atomic<i64>;
  stoppedByCancel: Atomic<i64>;
  streamStopped: Atomic<i64>;
  badHeaderRejected: Atomic<i64>;
};

class EchoImpl {
  probe: shared<ServerProbe>;

  constructor(probe: shared<ServerProbe>) {
    this.probe = probe;
  }

  async ping(req: PingReq, ctx: GrpcContext): Promise<PingReply | GrpcError> {
    const auth = ctx.getMetadata("x-auth") ?? "";
    const reqId = ctx.getMetadata("X-Request-Id") ?? "";
    const defTag = ctx.getMetadata("x-client-tag") ?? "";
    ctx.setHeader("x-server-id", "echo-1");
    ctx.setHeader("x-echo-auth", auth);
    ctx.setTrailer("x-trailer-req", reqId);
    ctx.setTrailer("x-trailer-tag", defTag);
    if (
      !ctx.setHeader("x-bad\\r\\nname", "ok") &&
      !ctx.setHeader("x-ok", "bad\\r\\nvalue") &&
      !ctx.setTrailer("grpc-status", "0")
    ) {
      this.probe.badHeaderRejected.add(1);
    }
    if (req.text === "fail") {
      ctx.setTrailer("x-error-detail", "custom-detail");
      return new GrpcError(GrpcStatus.FAILED_PRECONDITION, "planned failure");
    }
    let r = new PingReply();
    r.text = req.text + "|" + auth + "|" + reqId + "|" + defTag;
    r.hadDeadline = ctx.deadline !== null;
    const rem = ctx.remainingMs();
    r.remainingMs = rem !== null ? rem : -1;
    return r;
  }

  async slowWork(
    req: PingReq,
    ctx: GrpcContext,
  ): Promise<PingReply | GrpcError> {
    try {
      await sleep(req.delayMs, ctx.signal.clone());
    } catch (e) {
      if (ctx.deadlineExceeded) this.probe.stoppedByDeadline.add(1);
      else this.probe.stoppedByCancel.add(1);
      return new GrpcError(
        ctx.deadlineExceeded
          ? GrpcStatus.DEADLINE_EXCEEDED
          : GrpcStatus.CANCELLED,
        "stopped",
      );
    }
    let r = new PingReply();
    r.text = "finished:" + req.text;
    r.hadDeadline = ctx.deadline !== null;
    const rem = ctx.remainingMs();
    r.remainingMs = rem !== null ? rem : -1;
    return r;
  }

  async *streamTicks(
    req: PingReq,
    ctx: GrpcContext,
  ): AsyncGenerator<PingReply | GrpcError> {
    ctx.setHeader("x-stream-header", "started");
    const total = req.count > 0 ? req.count : 3;
    for (let i: i64 = 0; i < total; i++) {
      if (ctx.cancelled) {
        this.probe.streamStopped.add(1);
        return;
      }
      if (req.delayMs > 0) {
        try {
          await sleep(req.delayMs, ctx.signal.clone());
        } catch (e) {
          this.probe.streamStopped.add(1);
          return;
        }
      }
      let r = new PingReply();
      r.text = "tick:" + String(i);
      r.hadDeadline = ctx.deadline !== null;
      yield r;
    }
    ctx.setTrailer("x-stream-trailer", "done-" + String(total));
  }
}

function testTimeoutFormatAndParse() {
  assert(grpcFormatTimeout(0) === "0m", "0ms");
  assert(grpcFormatTimeout(-5) === "0m", "negative clamped to 0m");
  assert(grpcFormatTimeout(500) === "500m", "500ms");
  assert(grpcFormatTimeout(10000) === "10000m", "10s in ms");
  assert(grpcFormatTimeout(99999999) === "99999999m", "max 8-digit ms");
  assert(grpcFormatTimeout(100000000) === "100000S", "rolls over to seconds");
  assert(
    grpcFormatTimeout(100000000000) === "1666667M",
    "rolls over to minutes",
  );
  assert(
    grpcFormatTimeout(10000000000000) === "2777778H",
    "rolls over to hours",
  );
  assert(
    grpcFormatTimeout(9223372036854775807) === "99999999H",
    "i64 max clamps cleanly to 99999999H without signed overflow",
  );

  // Parsing all 6 units: n, u, m, S, M, H
  assert(grpcParseTimeout("0n") === 0, "0n");
  assert(grpcParseTimeout("1n") === 1, "1n rounds up to 1ms");
  assert(grpcParseTimeout("5000000n") === 5, "5000000n = 5ms");
  assert(grpcParseTimeout("0u") === 0, "0u");
  assert(grpcParseTimeout("500u") === 1, "500u rounds up to 1ms");
  assert(grpcParseTimeout("25000u") === 25, "25000u = 25ms");
  assert(grpcParseTimeout("500m") === 500, "500m");
  assert(grpcParseTimeout("10S") === 10000, "10S");
  assert(grpcParseTimeout("2M") === 120000, "2M");
  assert(grpcParseTimeout("1H") === 3600000, "1H");
  assert(
    grpcParseTimeout("99999999H") === 359999996400000,
    "max 8-digit hours without overflow",
  );

  // Malformed and overflow inputs rejected
  assert(grpcParseTimeout("") === null, "empty");
  assert(grpcParseTimeout("m") === null, "no digits");
  assert(grpcParseTimeout("100") === null, "no unit");
  assert(grpcParseTimeout("10s") === null, "lowercase s invalid");
  assert(grpcParseTimeout("10h") === null, "lowercase h invalid");
  assert(grpcParseTimeout("-5m") === null, "negative rejected");
  assert(grpcParseTimeout("+5m") === null, "plus rejected");
  assert(grpcParseTimeout("12 3m") === null, "space rejected");
  assert(grpcParseTimeout("100000000m") === null, "9 digits rejected");
  assert(
    grpcParseTimeout("99999999999999999999H") === null,
    "overflow digits rejected",
  );
}

function testMetadataValidation() {
  assert(grpcValidHeaderName("x-request-id"), "valid lowercase");
  assert(grpcValidHeaderName("X-Trace_Id.1"), "valid mixed case");
  assert(!grpcValidHeaderName(""), "empty rejected");
  assert(!grpcValidHeaderName(":path"), "pseudo-header rejected");
  assert(!grpcValidHeaderName("x-bad\\r\\nheader"), "CRLF in name rejected");
  assert(!grpcValidHeaderName("x-bad name"), "space in name rejected");
  assert(!grpcValidHeaderName("grpc-status"), "reserved grpc-status rejected");
  assert(
    !grpcValidHeaderName("grpc-timeout"),
    "reserved grpc-timeout rejected",
  );
  assert(
    !grpcValidHeaderName("grpc-status-details-bin"),
    "reserved grpc-status-details-bin rejected",
  );
  assert(
    !grpcValidHeaderName("grpc-previous-rpc-attempts"),
    "reserved grpc-previous-rpc-attempts rejected",
  );
  assert(!grpcValidHeaderName("content-type"), "reserved content-type rejected");

  assert(grpcValidHeaderValue("bearer token-123"), "valid printable ASCII");
  assert(!grpcValidHeaderValue("ok\\r\\ninjected: 1"), "CRLF in value rejected");
  assert(!grpcValidHeaderValue("ok\\ninjected"), "LF in value rejected");
  assert(!grpcValidHeaderValue("ok\\rinjected"), "CR in value rejected");
  assert(!grpcValidHeaderValue("bad\\0null"), "NUL in value rejected");

  const okRec = grpcValidateMetadata({ "x-a": "1", "x-b": "two" });
  assert(okRec === null, "valid record passes");
  const badRec = grpcValidateMetadata({ "x-a": "1\\r\\nx-evil: 2" });
  assert(
    badRec !== null && badRec.code === GrpcStatus.INVALID_ARGUMENT,
    "CRLF record fails with INVALID_ARGUMENT",
  );
  const badPairs: [string, string][] = [["bad header", "val"]];
  const badPairErr = grpcValidateMetadata(badPairs);
  assert(
    badPairErr !== null && badPairErr.code === GrpcStatus.INVALID_ARGUMENT,
    "bad pair header name fails with INVALID_ARGUMENT",
  );
  let okHdrs = new Headers();
  okHdrs.set("x-hdr-a", "val-a");
  assert(grpcValidateMetadata(okHdrs) === null, "valid Headers passes");
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  testTimeoutFormatAndParse();
  testMetadataValidation();

  const probe = shared<ServerProbe>({
    stoppedByDeadline: new Atomic(0),
    stoppedByCancel: new Atomic(0),
    streamStopped: new Atomic(0),
    badHeaderRejected: new Atomic(0),
  });
  const server = new GrpcServer();
  server.add(legacyService(new LegacyImpl()));
  server.add(echoService(new EchoImpl(probe.clone())));
  const found = shared({ port: new Atomic(0) });
  const stop = new AbortController();
  const srvTask = spawn(serveGrpcTest(server.handler(), stop.signal, found.clone()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  // 1. Legacy service without GrpcContext, called without options.
  const legacy = new LegacyClient(url);
  let lreq = new PingReq();
  lreq.text = "plain";
  const lres = await legacy.echo(lreq);
  assert(lres.text === "legacy:plain", "legacy call without options");

  // 2. Client with default metadata and default timeout; per-call Record metadata & callbacks.
  const client = new EchoClient(url, {
    timeout: 5000,
    metadata: { "x-client-tag": "default-tag", "x-auth": "default-auth" },
  });
  assert(client.timeout === 5000, "client exposes default timeout");

  let req = new PingReq();
  req.text = "hello";
  const cbSeen = shared({
    hdr: new Lock({ v: "" }),
    trl: new Lock({ v: "" }),
  });
  const hdrBox = cbSeen.clone();
  const trlBox = cbSeen.clone();
  const reply1 = await client.ping(req, {
    metadata: { "X-Auth": "secret-1", "x-request-id": "req-42" },
    onHeaders: (h: Map<string, string>) => {
      const val = h.get("x-server-id") ?? "";
      hdrBox.hdr.update((s) => {
        s.v = val;
      });
    },
    onTrailers: (t: Map<string, string>) => {
      const val = t.get("x-trailer-req") ?? "";
      trlBox.trl.update((s) => {
        s.v = val;
      });
    },
  });
  assert(
    reply1.text === "hello|secret-1|req-42|default-tag",
    "server received merged caller metadata: " + reply1.text,
  );
  assert(reply1.hadDeadline, "server saw grpc-timeout deadline");
  assert(
    reply1.remainingMs > 0 && reply1.remainingMs <= 5000,
    "remainingMs within default timeout: " + String(reply1.remainingMs),
  );
  const lastH = client.lastHeaders();
  const lastT = client.lastTrailers();
  assert(lastH.get("x-server-id") === "echo-1", "client read response header");
  assert(
    lastH.get("x-echo-auth") === "secret-1",
    "client read echoed auth header",
  );
  assert(
    lastT.get("x-trailer-req") === "req-42",
    "client read response trailer",
  );
  assert(
    lastT.get("x-trailer-tag") === "default-tag",
    "client read default tag trailer",
  );
  assert(
    cbSeen.hdr.update((s) => s.v.clone()) === "echo-1",
    "onHeaders callback fired",
  );
  assert(
    cbSeen.trl.update((s) => s.v.clone()) === "req-42",
    "onTrailers callback fired",
  );
  assert(
    probe.badHeaderRejected.load() >= 1,
    "server rejected CRLF/reserved response headers",
  );

  // 3. Headers metadata and error trailing metadata.
  let hdrMeta = new Headers();
  hdrMeta.set("x-request-id", "hdr-99");
  let failReq = new PingReq();
  failReq.text = "fail";
  let gotErrMeta = "";
  let gotErrCode: i64 = 0;
  try {
    await client.ping(failReq, { metadata: hdrMeta });
  } catch (e) {
    if (e instanceof GrpcError) {
      gotErrCode = e.code;
      gotErrMeta = e.metadata.get("x-error-detail") ?? "";
    }
  }
  assert(
    gotErrCode === GrpcStatus.FAILED_PRECONDITION,
    "error status code preserved",
  );
  assert(
    gotErrMeta === "custom-detail",
    "error trailing metadata received: " + gotErrMeta,
  );

  // 4. Client rejects CRLF injection in outgoing metadata before sending.
  let crlfCode: i64 = 0;
  try {
    await client.ping(req, { metadata: { "x-inject": "bad\\r\\nvalue" } });
  } catch (e) {
    if (e instanceof GrpcError) crlfCode = e.code;
  }
  assert(
    crlfCode === GrpcStatus.INVALID_ARGUMENT,
    "client blocks CRLF metadata injection",
  );

  // 5. Default client timeout causes DEADLINE_EXCEEDED on slow server method, and server stops.
  const shortClient = new EchoClient(url, { timeout: 80 });
  let slowReq = new PingReq();
  slowReq.text = "slow";
  slowReq.delayMs = 2000;
  let deadlineCode: i64 = 0;
  try {
    await shortClient.slowWork(slowReq);
  } catch (e) {
    if (e instanceof GrpcError) deadlineCode = e.code;
  }
  assert(
    deadlineCode === GrpcStatus.DEADLINE_EXCEEDED,
    "default timeout gave DEADLINE_EXCEEDED, got " + String(deadlineCode),
  );
  for (let i = 0; i < 50 && probe.stoppedByDeadline.load() === 0; i++)
    await sleep(10);
  assert(
    probe.stoppedByDeadline.load() >= 1,
    "server stopped work when deadline expired",
  );

  // 6. Per-call timeout overrides short client default so a 60ms call succeeds.
  let mediumReq = new PingReq();
  mediumReq.text = "ok-override";
  mediumReq.delayMs = 60;
  const overrideReply = await shortClient.slowWork(mediumReq, {
    timeout: 2000,
  });
  assert(
    overrideReply.text === "finished:ok-override",
    "per-call timeout overrode short client default",
  );

  // 7. Per-call timeout of 0 immediately fails with DEADLINE_EXCEEDED.
  let zeroCode: i64 = 0;
  try {
    await client.ping(req, { timeout: 0 });
  } catch (e) {
    if (e instanceof GrpcError) zeroCode = e.code;
  }
  assert(
    zeroCode === GrpcStatus.DEADLINE_EXCEEDED,
    "timeout 0 gave DEADLINE_EXCEEDED",
  );

  // 8. Pre-aborted AbortSignal immediately fails with CANCELLED.
  const preAbort = new AbortController();
  preAbort.abort();
  let preAbortCode: i64 = 0;
  try {
    await client.ping(req, { signal: preAbort.signal });
  } catch (e) {
    if (e instanceof GrpcError) preAbortCode = e.code;
  }
  assert(
    preAbortCode === GrpcStatus.CANCELLED,
    "pre-aborted signal gave CANCELLED",
  );

  // 9. Mid-call cancellation via AbortSignal ends with CANCELLED and stops server work.
  const midAbort = new AbortController();
  const midSig = midAbort.signal;
  const aborter = spawn(async () => {
    await sleep(60);
    midAbort.abort();
  });
  let cancelCode: i64 = 0;
  try {
    await client.slowWork(slowReq, { signal: midSig });
  } catch (e) {
    if (e instanceof GrpcError) cancelCode = e.code;
  }
  await aborter;
  assert(
    cancelCode === GrpcStatus.CANCELLED,
    "mid-call abort gave CANCELLED, got " + String(cancelCode),
  );
  for (let i = 0; i < 50 && probe.stoppedByCancel.load() === 0; i++)
    await sleep(10);
  assert(
    probe.stoppedByCancel.load() >= 1,
    "server stopped work when caller cancelled",
  );

  // 10. Server streaming: headers, trailers, and deadline mid-stream.
  let streamReq = new PingReq();
  streamReq.count = 2;
  streamReq.delayMs = 10;
  let ticks: string[] = [];
  for await (const item of client.streamTicks(streamReq)) {
    ticks.push(item.text);
  }
  assert(
    ticks.length === 2 && ticks[0] === "tick:0" && ticks[1] === "tick:1",
    "stream received all ticks",
  );
  assert(
    client.lastHeaders().get("x-stream-header") === "started",
    "stream response header received",
  );
  assert(
    client.lastTrailers().get("x-stream-trailer") === "done-2",
    "stream response trailer received",
  );

  let slowStreamReq = new PingReq();
  slowStreamReq.count = 20;
  slowStreamReq.delayMs = 50;
  let streamGot = 0;
  let streamDeadlineCode: i64 = 0;
  try {
    for await (const _item of client.streamTicks(slowStreamReq, {
      timeout: 120,
    })) {
      streamGot += 1;
    }
  } catch (e) {
    if (e instanceof GrpcError) streamDeadlineCode = e.code;
  }
  assert(
    streamDeadlineCode === GrpcStatus.DEADLINE_EXCEEDED,
    "slow stream ended with DEADLINE_EXCEEDED, got " +
      String(streamDeadlineCode),
  );
  assert(streamGot < 20, "stream stopped before all 20 items");
  for (let i = 0; i < 50 && probe.streamStopped.load() === 0; i++)
    await sleep(10);
  assert(
    probe.streamStopped.load() >= 1,
    "server streaming generator stopped on deadline",
  );

  // 11. Malformed grpc-timeout header sent directly to server returns INVALID_ARGUMENT (3).
  let badHdrs = new Headers();
  badHdrs.set("content-type", "application/grpc");
  badHdrs.set("te", "trailers");
  badHdrs.set("grpc-timeout", "999999999999H");
  const badConn = await TcpStream.connect("127.0.0.1", found.port.load(), new AbortController().signal);
  const emptyFrame: u8[] = [0, 0, 0, 0, 0];
  const badReply = await Http2.exchange(
    badConn,
    "http",
    "POST",
    "127.0.0.1:" + String(found.port.load()),
    "/test.Echo/Ping",
    badHdrs,
    emptyFrame,
    new AbortController().signal,
  );
  assert(
    badReply.trailers.get("grpc-status") === "3",
    "malformed grpc-timeout returned INVALID_ARGUMENT (3), got " +
      (badReply.trailers.get("grpc-status") ?? "null"),
  );

  stop.abort();
  await srvTask;
  console.log("ok");
}
`,
    );
  } finally {
    removed(dir);
  }
});
