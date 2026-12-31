// std:grpc: client-streaming and bidirectional-streaming RPCs over multiplexed HTTP/2
// with flow control each way, independent half-close, early termination on either side,
// reflection streaming flags, and incoming request size enforcement.
// case: grpc_client_stream_aggregate
// expect: sum: 100 count: 4 bytes: 81920
// expect: header: ok-hdr trailer: ok-trl
// expect: client meta seen: client-42
import { message, service, GrpcContext, GrpcError, GrpcServer } from "std:grpc";

@message
class NumChunk {
  value: i64 = 0;
  payload: u8[] = [];
}

@message
class SumReply {
  sum: i64 = 0;
  count: i64 = 0;
  totalBytes: i64 = 0;
  seenMeta: string = "";
}

@service("calc.Aggregator")
interface Aggregator {
  sum(requests: AsyncGenerator<NumChunk>, ctx: GrpcContext): Promise<SumReply>;
}

class AggregatorImpl {
  async sum(
    requests: AsyncGenerator<NumChunk>,
    ctx: GrpcContext,
  ): Promise<SumReply> {
    ctx.setHeader("x-agg-hdr", "ok-hdr");
    let sum: i64 = 0;
    let count: i64 = 0;
    let totalBytes: i64 = 0;
    for await (const item of requests) {
      sum += item.value;
      count += 1;
      totalBytes += item.payload.length as i64;
    }
    ctx.setTrailer("x-agg-trl", "ok-trl");
    let r = new SumReply();
    r.sum = sum;
    r.count = count;
    r.totalBytes = totalBytes;
    r.seenMeta = ctx.getMetadata("x-client-id") ?? "";
    return r;
  }
}

async function* sendChunks(): AsyncGenerator<NumChunk> {
  // 4 * 20 KiB = 80 KiB > 65535-byte initial HTTP/2 stream window, exercising
  // client->server HTTP/2 flow control (WINDOW_UPDATE) before half-close.
  let block: u8[] = [];
  block.reserve(20480);
  for (let i: i64 = 0; i < 20480; i++) block.push((i & 255) as u8);
  const vals: i64[] = [10, 20, 30, 40];
  for (const v of vals) {
    let c = new NumChunk();
    c.value = v;
    c.payload = block.clone();
    yield c;
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  server.add(aggregatorService(new AggregatorImpl()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    server.serve({
      port: 0,
      hostname: "127.0.0.1",
      signal: stop.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    }),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new AggregatorClient(url);
  const reply = await client.sum(sendChunks(), {
    metadata: { "x-client-id": "client-42" },
  });
  console.log(
    "sum:",
    reply.sum,
    "count:",
    reply.count,
    "bytes:",
    reply.totalBytes,
  );
  const hdrs = client.lastHeaders();
  const trls = client.lastTrailers();
  console.log(
    "header:",
    hdrs.get("x-agg-hdr") ?? "",
    "trailer:",
    trls.get("x-agg-trl") ?? "",
  );
  console.log("client meta seen:", reply.seenMeta);

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_bidi_stream_ping_pong
// expect: got res 1 before sending req 2: echo:ping-1
// expect: got res 2: echo:ping-2
// expect: got final res 3 after half-close: done:2
import { message, service, GrpcError, GrpcServer } from "std:grpc";

@message
class ChatMsg {
  text: string = "";
}

@service("chat.Echo")
interface ChatEcho {
  converse(requests: AsyncGenerator<ChatMsg>): AsyncGenerator<ChatMsg>;
}

class ChatEchoImpl {
  async *converse(requests: AsyncGenerator<ChatMsg>): AsyncGenerator<ChatMsg> {
    let count: i64 = 0;
    for await (const req of requests) {
      count += 1;
      let reply = new ChatMsg();
      reply.text = "echo:" + req.text;
      yield reply;
    }
    // After the client half-closes, send a final summary frame before closing.
    let finalMsg = new ChatMsg();
    finalMsg.text = "done:" + String(count);
    yield finalMsg;
  }
}

async function* pingPongRequests(
  gate: Channel<boolean>,
): AsyncGenerator<ChatMsg> {
  let m1 = new ChatMsg();
  m1.text = "ping-1";
  yield m1;
  // Block until the client receives response 1 from the server before sending request 2.
  await gate.receive();
  let m2 = new ChatMsg();
  m2.text = "ping-2";
  yield m2;
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  server.add(chatEchoService(new ChatEchoImpl()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    server.serve({
      port: 0,
      hostname: "127.0.0.1",
      signal: stop.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    }),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new ChatEchoClient(url);
  const gate = new Channel<boolean>(1);
  let idx: i64 = 0;
  for await (const res of client.converse(pingPongRequests(gate.clone()))) {
    idx += 1;
    if (idx === 1) {
      console.log("got res 1 before sending req 2:", res.text);
      gate.trySend(true);
    } else if (idx === 2) {
      console.log("got res 2:", res.text);
    } else if (idx === 3) {
      console.log("got final res 3 after half-close:", res.text);
    }
  }

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_server_early_error_mid_client_stream
// expect: early error: 7 denied mid-stream
// expect: client stopped early: true
// expect: after early error unary: still-ok
import { message, service, GrpcError, GrpcServer, GrpcStatus } from "std:grpc";

@message
class AuthChunk {
  token: string = "";
}

@message
class AuthReply {
  ok: string = "";
}

@service("auth.Gate")
interface AuthGate {
  ping(req: AuthChunk): Promise<AuthReply>;
  upload(requests: AsyncGenerator<AuthChunk>): Promise<AuthReply | GrpcError>;
}

class AuthGateImpl {
  async ping(req: AuthChunk): Promise<AuthReply> {
    let r = new AuthReply();
    r.ok = req.token;
    return r;
  }

  async upload(
    requests: AsyncGenerator<AuthChunk>,
  ): Promise<AuthReply | GrpcError> {
    for await (const item of requests) {
      if (item.token === "bad") {
        return new GrpcError(GrpcStatus.PERMISSION_DENIED, "denied mid-stream");
      }
    }
    let r = new AuthReply();
    r.ok = "accepted";
    return r;
  }
}

async function* slowSender(
  sentCount: shared<{ n: Atomic<i64> }>,
): AsyncGenerator<AuthChunk> {
  let first = new AuthChunk();
  first.token = "bad";
  sentCount.n.add(1);
  yield first;
  for (let i: i64 = 0; i < 50; i++) {
    await sleep(30);
    let more = new AuthChunk();
    more.token = "more-" + String(i);
    sentCount.n.add(1);
    yield more;
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  server.add(authGateService(new AuthGateImpl()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    server.serve({
      port: 0,
      hostname: "127.0.0.1",
      signal: stop.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    }),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new AuthGateClient(url);
  const sent = shared({ n: new Atomic(0) });
  let errCode: i64 = 0;
  let errMsg = "";
  try {
    await client.upload(slowSender(sent.clone()));
  } catch (e) {
    if (e instanceof GrpcError) {
      errCode = e.code;
      errMsg = e.message;
    }
  }
  console.log("early error:", errCode, errMsg);
  console.log("client stopped early:", sent.n.load() < 10);

  let pReq = new AuthChunk();
  pReq.token = "still-ok";
  const pRes = await client.ping(pReq);
  console.log("after early error unary:", pRes.ok);

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_client_abort_and_early_break_mid_bidi
// expect: abort code: 1
// expect: server saw cancel 1: true
// expect: early break got: 2
// expect: server saw cancel 2: true
// expect: connection still healthy: alive-ok
import { message, service, GrpcContext, GrpcError, GrpcServer } from "std:grpc";

@message
class BidiMsg {
  label: string = "";
}

@service("bidi.Cancel")
interface BidiCancel {
  ping(req: BidiMsg): Promise<BidiMsg>;
  duplex(
    requests: AsyncGenerator<BidiMsg>,
    ctx: GrpcContext,
  ): AsyncGenerator<BidiMsg>;
}

class BidiCancelImpl {
  cancelled: shared<{ n: Atomic<i64> }>;

  constructor(cancelled: shared<{ n: Atomic<i64> }>) {
    this.cancelled = cancelled;
  }

  async ping(req: BidiMsg): Promise<BidiMsg> {
    let r = new BidiMsg();
    r.label = req.label;
    return r;
  }

  async *duplex(
    requests: AsyncGenerator<BidiMsg>,
    ctx: GrpcContext,
  ): AsyncGenerator<BidiMsg> {
    for await (const req of requests) {
      if (ctx.cancelled) break;
      let r = new BidiMsg();
      r.label = "re:" + req.label;
      yield r;
    }
    if (ctx.cancelled) this.cancelled.n.add(1);
  }
}

async function* pacedRequests(): AsyncGenerator<BidiMsg> {
  for (let i: i64 = 0; i < 100; i++) {
    let m = new BidiMsg();
    m.label = "m-" + String(i);
    yield m;
    await sleep(20);
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const probe = shared({ n: new Atomic(0) });
  const server = new GrpcServer();
  server.add(bidiCancelService(new BidiCancelImpl(probe.clone())));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    server.serve({
      port: 0,
      hostname: "127.0.0.1",
      signal: stop.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    }),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new BidiCancelClient(url);

  // 1. Abort mid-bidi-stream via AbortSignal.
  const ctrl = new AbortController();
  let abortCode: i64 = 0;
  let seen1: i64 = 0;
  try {
    for await (const _r of client.duplex(pacedRequests(), {
      signal: ctrl.signal,
    })) {
      seen1 += 1;
      if (seen1 === 2) ctrl.abort();
    }
  } catch (e) {
    if (e instanceof GrpcError) abortCode = e.code;
  }
  console.log("abort code:", abortCode);
  for (let i = 0; i < 100 && probe.n.load() < 1; i++) await sleep(10);
  console.log("server saw cancel 1:", probe.n.load() >= 1);

  // 2. Break out of `for await` early mid-bidi-stream.
  let seen2: i64 = 0;
  for await (const _r of client.duplex(pacedRequests())) {
    seen2 += 1;
    if (seen2 === 2) break;
  }
  console.log("early break got:", seen2);
  for (let i = 0; i < 100 && probe.n.load() < 2; i++) await sleep(10);
  console.log("server saw cancel 2:", probe.n.load() >= 2);

  // 3. Shared HTTP/2 connection stays healthy for subsequent calls.
  let p = new BidiMsg();
  p.label = "alive-ok";
  const pRes = await client.ping(p);
  console.log("connection still healthy:", pRes.label);

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_stream_reflection_and_oversized
// expect: Unary false false
// expect: ServerStream false true
// expect: ClientStream true false
// expect: BidiStream true true
// expect: oversized request status: 8
// expect: idle data closed conn: true
import {
  message,
  service,
  decodeFileDescriptorProto,
  GrpcError,
  GrpcServer,
  ServerReflectionClient,
} from "std:grpc";

@message
class Item {
  v: string = "";
}

@service("modes.AllModes")
interface AllModes {
  unary(req: Item): Promise<Item>;
  serverStream(req: Item): AsyncGenerator<Item>;
  clientStream(requests: AsyncGenerator<Item>): Promise<Item>;
  bidiStream(requests: AsyncGenerator<Item>): AsyncGenerator<Item>;
}

class AllModesImpl {
  async unary(req: Item): Promise<Item> {
    return req;
  }

  async *serverStream(req: Item): AsyncGenerator<Item> {
    yield req;
  }

  async clientStream(requests: AsyncGenerator<Item>): Promise<Item> {
    let last = new Item();
    for await (const r of requests) last = r;
    return last;
  }

  async *bidiStream(requests: AsyncGenerator<Item>): AsyncGenerator<Item> {
    for await (const r of requests) yield r;
  }
}

async function sendOversizedClientFrame(
  port: i64,
): Promise<i64> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let block: u8[] = [];
  Http2.putField(block, ":method", "POST");
  Http2.putField(block, ":scheme", "http");
  Http2.putField(block, ":authority", "127.0.0.1:" + String(port));
  Http2.putField(block, ":path", "/modes.AllModes/ClientStream");
  Http2.putField(block, "content-type", "application/grpc");
  Http2.putField(block, "te", "trailers");
  let opening = Http2.preface();
  const settingsPairs: i64[] = [2, 0];
  for (const b of Http2.settings(settingsPairs)) opening.push(b);
  for (const b of Http2.headers(1, block, false, 16384)) opening.push(b);
  // 5-byte gRPC frame prefix declaring a 32 MiB message (> 16 MiB limit).
  const badData: u8[] = [0, 2, 0, 0, 0, 1, 2];
  for (const b of Http2.frame(0, 1, 1, badData)) opening.push(b);
  await conn.write(opening);

  let hpack = new Http2Hpack(65536);
  let buffer: u8[] = [];
  let grpcStatus: i64 = -1;
  const stop = new AbortController();
  const sig = stop.signal;
  while (grpcStatus < 0) {
    await Http2.more(conn, buffer, 9, sig);
    const len = Http2.frameLength(buffer);
    await Http2.more(conn, buffer, 9 + len, sig);
    const f = Http2.take(buffer);
    if (f.kind === 4 && (f.flags & 1) === 0) {
      const empty: u8[] = [];
      await conn.write(Http2.frame(4, 1, 0, empty));
    } else if (f.kind === 1 && f.id === 1) {
      const frag = Http2.unpadded(f.payload, f.flags, true);
      if (frag !== null) {
        const decoded = hpack.decode(frag, 4096);
        if (decoded !== null) {
          for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
            if (decoded[i] === "grpc-status") {
              grpcStatus = parseInt(decoded[i + 1]) ?? -1;
            }
          }
        }
      }
      if ((f.flags & 1) !== 0) break;
    } else if (f.kind === 3 && f.id === 1) {
      break;
    }
  }
  conn.shutdown("both");
  return grpcStatus;
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer({ reflection: true });
  server.add(allModesService(new AllModesImpl()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    server.serve({
      port: 0,
      hostname: "127.0.0.1",
      signal: stop.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    }),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const url = "http://127.0.0.1:" + String(port);

  const refl = new ServerReflectionClient(url);
  const files = await refl.fileByFilename("modes/allmodes.proto");
  const fd = decodeFileDescriptorProto(files[0]);
  const svc = fd.services![0].clone();
  for (const m of svc.methods) {
    console.log(m.name, m.clientStreaming === true, m.serverStreaming === true);
  }
  refl.close();

  const status = await sendOversizedClientFrame(port);
  console.log("oversized request status:", status);

  const idleClosed = await sendIdleStreamData(port);
  console.log("idle data closed conn:", idleClosed);

  stop.abort();
  await srv;
}

async function sendIdleStreamData(
  port: i64,
): Promise<boolean> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let opening = Http2.preface();
  const settingsPairs: i64[] = [2, 0];
  for (const b of Http2.settings(settingsPairs)) opening.push(b);
  // Send a DATA frame on idle stream 1 before any HEADERS frame.
  const payload: u8[] = [1, 2, 3];
  for (const b of Http2.frame(0, 1, 1, payload)) opening.push(b);
  await conn.write(opening);
  const stop = new AbortController();
  const sig = stop.signal;
  let closed = false;
  for (let i = 0; i < 16; i++) {
    try {
      const got = await conn.read(4096, sig.clone());
      if (got.length === 0) {
        closed = true;
        break;
      }
    } catch (_e) {
      closed = true;
      break;
    }
  }
  conn.shutdown("both");
  return closed;
}
