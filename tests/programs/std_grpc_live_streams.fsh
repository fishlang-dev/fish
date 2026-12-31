// std:grpc: live server-stream delivery, multiplexed shared HTTP/2 connection with
// per-stream flow control, automatic connection replacement, and mid-stream cancellation.
// case: grpc_live_stream_arrival
// expect: got msg 1 before gate: live-1
// expect: got msg 2 after gate: live-2
// expect: error stream msg 1: before-err
// expect: error stream status: 10 aborted mid-stream
import { message, service, GrpcError, GrpcServer, GrpcStatus } from "std:grpc";

@message
class LiveReq {
  tag: string = "";
  failAfterFirst: boolean = false;
}

@message
class LiveReply {
  text: string = "";
}

@service("live.Streamer")
interface LiveStreamer {
  stream(req: LiveReq): AsyncGenerator<LiveReply | GrpcError>;
}

class LiveStreamerImpl {
  gate: Channel<boolean>;

  constructor(gate: Channel<boolean>) {
    this.gate = gate;
  }

  async *stream(req: LiveReq): AsyncGenerator<LiveReply | GrpcError> {
    let first = new LiveReply();
    first.text = req.tag + "-1";
    yield first;
    if (req.failAfterFirst) {
      yield new GrpcError(GrpcStatus.ABORTED, "aborted mid-stream");
      return;
    }
    // Block until the client confirms it already received message 1.
    await this.gate.receive();
    let second = new LiveReply();
    second.text = req.tag + "-2";
    yield second;
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const gate = new Channel<boolean>(1);
  const server = new GrpcServer();
  server.add(liveStreamerService(new LiveStreamerImpl(gate.clone())));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new LiveStreamerClient(url);
  let req = new LiveReq();
  req.tag = "live";
  let count: i64 = 0;
  for await (const r of client.stream(req)) {
    count += 1;
    if (count === 1) {
      console.log("got msg 1 before gate:", r.text);
      gate.trySend(true);
    } else if (count === 2) {
      console.log("got msg 2 after gate:", r.text);
    }
  }

  let errReq = new LiveReq();
  errReq.tag = "before-err";
  errReq.failAfterFirst = true;
  let errCode: i64 = 0;
  let errMsg = "";
  let firstBeforeErr = "";
  try {
    for await (const r of client.stream(errReq)) {
      firstBeforeErr = r.text;
    }
  } catch (e) {
    if (e instanceof GrpcError) {
      errCode = e.code;
      errMsg = e.message;
    }
  }
  console.log("error stream msg 1:", firstBeforeErr.slice(0, 10));
  console.log("error stream status:", errCode, errMsg);

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_multiplexed_flow_control
// expect: slow chunk 0 len: 20480
// expect: fast unary results: u-0, u-1, u-2, u-3
// expect: fast stream results: f-0, f-1, f-2
// expect: slow stream total: 6 122880
// expect: tcp connections: 1
import { message, service, GrpcError, GrpcServer } from "std:grpc";

@message
class MuxReq {
  label: string = "";
  chunks: i64 = 0;
  chunkBytes: i64 = 0;
}

@message
class MuxReply {
  label: string = "";
  payload: u8[] = [];
}

@service("mux.Service")
interface MuxService {
  fastUnary(req: MuxReq): Promise<MuxReply>;
  fastStream(req: MuxReq): AsyncGenerator<MuxReply>;
  slowBulk(req: MuxReq): AsyncGenerator<MuxReply>;
}

class MuxServiceImpl {
  async fastUnary(req: MuxReq): Promise<MuxReply> {
    let r = new MuxReply();
    r.label = req.label;
    return r;
  }

  async *fastStream(req: MuxReq): AsyncGenerator<MuxReply> {
    for (let i: i64 = 0; i < req.chunks; i++) {
      let r = new MuxReply();
      r.label = req.label + "-" + String(i);
      yield r;
    }
  }

  async *slowBulk(req: MuxReq): AsyncGenerator<MuxReply> {
    let block: u8[] = [];
    block.reserve(req.chunkBytes);
    for (let i: i64 = 0; i < req.chunkBytes; i++) block.push((i & 255) as u8);
    for (let i: i64 = 0; i < req.chunks; i++) {
      let r = new MuxReply();
      r.label = req.label + "-" + String(i);
      r.payload = block.clone();
      yield r;
    }
  }
}

async function pipeHalf(
  src: TcpStream,
  dst: TcpStream,
  stop: AbortSignal,
): Promise<void> {
  try {
    while (!stop.aborted) {
      const data = await src.read(65536, stop.clone());
      if (data.length === 0) break;
      await dst.write(data, stop.clone());
    }
  } catch (_e) {}
  dst.shutdown("write");
}

async function runProxy(
  backendPort: i64,
  proxyPortOut: shared<{ port: Atomic<i64>; conns: Atomic<i64> }>,
  stop: AbortSignal,
): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  proxyPortOut.port.store(listener.port);
  const active = shared({ n: new Atomic(0) });
  while (!stop.aborted) {
    try {
      const clientConn = await listener.accept(stop.clone());
      proxyPortOut.conns.add(1);
      const s = stop.clone();
      const a = active.clone();
      a.n.add(1);
      spawn(async () => {
        try {
          const backendConn = await TcpStream.connect(
            "127.0.0.1",
            backendPort,
            s.clone(),
          );
          const t1 = spawn(
            pipeHalf(clientConn.clone(), backendConn.clone(), s.clone()),
          );
          const t2 = spawn(
            pipeHalf(backendConn.clone(), clientConn.clone(), s.clone()),
          );
          await t1;
          await t2;
          clientConn.shutdown("both");
          backendConn.shutdown("both");
        } catch (_e) {
          clientConn.shutdown("both");
        }
        a.n.sub(1);
      });
    } catch (_e) {
      break;
    }
  }
  while (active.n.load() > 0) await sleep(5);
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  server.add(muxServiceService(new MuxServiceImpl()));
  const backend = shared({ port: new Atomic(0) });
  const backendSeen = backend.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          backendSeen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (backend.port.load() === 0) await sleep(1);

  const proxy = shared({ port: new Atomic(0), conns: new Atomic(0) });
  const proxyTask = spawn(
    runProxy(backend.port.load(), proxy.clone(), stop.signal),
  );
  while (proxy.port.load() === 0) await sleep(1);

  const url = "http://127.0.0.1:" + String(proxy.port.load());
  const client = new MuxServiceClient(url);
  const bulkClient = client.clone();
  const fastClient = client.clone();

  // Start a bulk server stream (6 * 20 KiB = 120 KiB > 65535-byte stream window),
  // read only the first chunk, and pause reading so this stream backpressures.
  let bulkReq = new MuxReq();
  bulkReq.label = "bulk";
  bulkReq.chunks = 6;
  bulkReq.chunkBytes = 20480;
  let bulkGen = bulkClient.slowBulk(bulkReq);
  const firstStep = await bulkGen.next();
  assert(firstStep.done === false, "expected first bulk chunk");
  let slowChunks: i64 = 1;
  let slowBytes: i64 = firstStep.value.payload.length as i64;
  console.log("slow chunk 0 len:", slowBytes);

  // While slowBulk is paused and filling its per-stream receive window, fire 4 concurrent
  // unary calls and a concurrent fast stream on the exact same client.
  let u0 = new MuxReq();
  u0.label = "u-0";
  let u1 = new MuxReq();
  u1.label = "u-1";
  let u2 = new MuxReq();
  u2.label = "u-2";
  let u3 = new MuxReq();
  u3.label = "u-3";
  let fReq = new MuxReq();
  fReq.label = "f";
  fReq.chunks = 3;

  const fastStreamTask = spawn(async () => {
    let out: string[] = [];
    for await (const r of fastClient.fastStream(fReq)) out.push(r.label);
    return out;
  });

  const [r0, r1, r2, r3] = await Promise.all([
    client.fastUnary(u0),
    client.fastUnary(u1),
    client.fastUnary(u2),
    client.fastUnary(u3),
  ]);
  const fastOut = await fastStreamTask;
  console.log(
    "fast unary results:",
    [r0.label, r1.label, r2.label, r3.label].join(", "),
  );
  console.log("fast stream results:", fastOut.join(", "));

  // Resume reading the paused slowBulk stream; per-stream WINDOW_UPDATEs let the
  // remaining chunks flow to completion.
  while (true) {
    const step = await bulkGen.next();
    if (step.done !== false) break;
    slowChunks += 1;
    slowBytes += step.value.payload.length as i64;
  }
  console.log("slow stream total:", slowChunks, slowBytes);
  console.log("tcp connections:", proxy.conns.load());

  client.close();
  stop.abort();
  await proxyTask;
  await srv;
}
// case: grpc_reconnect_after_drop
// expect: before drop: hello-1
// expect: mid-stream msg 1: live-0
// expect: dropped status: 14
// expect: after reconnect: hello-2
// expect: stream after reconnect: ok-0, ok-1
// expect: tcp connections: 2
import { message, service, GrpcError, GrpcServer, GrpcStatus } from "std:grpc";

@message
class ReconReq {
  name: string = "";
  hold: boolean = false;
}

@message
class ReconReply {
  text: string = "";
}

@service("recon.Echo")
interface ReconEcho {
  say(req: ReconReq): Promise<ReconReply>;
  stream(req: ReconReq): AsyncGenerator<ReconReply>;
}

class ReconEchoImpl {
  async say(req: ReconReq): Promise<ReconReply> {
    let r = new ReconReply();
    r.text = req.name;
    return r;
  }

  async *stream(req: ReconReq): AsyncGenerator<ReconReply> {
    if (req.hold) {
      let first = new ReconReply();
      first.text = req.name + "-0";
      yield first;
      await sleep(5000);
      return;
    }
    for (let i: i64 = 0; i < 2; i++) {
      let r = new ReconReply();
      r.text = req.name + "-" + String(i);
      yield r;
    }
  }
}

async function pipeDropHalf(
  src: TcpStream,
  dst: TcpStream,
  stop: AbortSignal,
): Promise<void> {
  try {
    while (!stop.aborted) {
      const data = await src.read(65536, stop.clone());
      if (data.length === 0) break;
      await dst.write(data, stop.clone());
    }
  } catch (_e) {}
  dst.shutdown("both");
  src.shutdown("both");
}

async function runDroppableProxy(
  backendPort: i64,
  state: shared<{
    port: Atomic<i64>;
    conns: Atomic<i64>;
    dropCtrl: Lock<AbortController[]>;
  }>,
  stop: AbortSignal,
): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  state.port.store(listener.port);
  const active = shared({ n: new Atomic(0) });
  while (!stop.aborted) {
    try {
      const clientConn = await listener.accept(stop.clone());
      state.conns.add(1);
      const connDrop = new AbortController();
      state.dropCtrl.update((list) => {
        list.splice(0);
        list.push(connDrop.clone());
      });
      const connSig = AbortSignal.any([stop.clone(), connDrop.signal]);
      const a = active.clone();
      a.n.add(1);
      spawn(async () => {
        try {
          const backendConn = await TcpStream.connect(
            "127.0.0.1",
            backendPort,
            connSig.clone(),
          );
          const t1 = spawn(
            pipeDropHalf(
              clientConn.clone(),
              backendConn.clone(),
              connSig.clone(),
            ),
          );
          const t2 = spawn(
            pipeDropHalf(
              backendConn.clone(),
              clientConn.clone(),
              connSig.clone(),
            ),
          );
          await t1;
          await t2;
          clientConn.shutdown("both");
          backendConn.shutdown("both");
        } catch (_e) {
          clientConn.shutdown("both");
        }
        a.n.sub(1);
      });
    } catch (_e) {
      break;
    }
  }
  while (active.n.load() > 0) await sleep(5);
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const server = new GrpcServer();
  server.add(reconEchoService(new ReconEchoImpl()));
  const backend = shared({ port: new Atomic(0) });
  const backendSeen = backend.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          backendSeen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (backend.port.load() === 0) await sleep(1);

  const noCtrls: AbortController[] = [];
  const proxy = shared({
    port: new Atomic(0),
    conns: new Atomic(0),
    dropCtrl: new Lock(noCtrls),
  });
  const proxyTask = spawn(
    runDroppableProxy(backend.port.load(), proxy.clone(), stop.signal),
  );
  while (proxy.port.load() === 0) await sleep(1);

  const url = "http://127.0.0.1:" + String(proxy.port.load());
  const client = new ReconEchoClient(url);

  let req1 = new ReconReq();
  req1.name = "hello-1";
  const r1 = await client.say(req1);
  console.log("before drop:", r1.text);

  // Start a live stream, receive msg 1, then sever the TCP connection mid-stream.
  let holdReq = new ReconReq();
  holdReq.name = "live";
  holdReq.hold = true;
  let dropCode: i64 = 0;
  try {
    for await (const item of client.stream(holdReq)) {
      console.log("mid-stream msg 1:", item.text);
      proxy.dropCtrl.update((list) => {
        if (list.length > 0) list[0].abort();
      });
    }
  } catch (e) {
    if (e instanceof GrpcError) dropCode = e.code;
  }
  console.log("dropped status:", dropCode);

  // Subsequent calls on the same client transparently open a replacement connection.
  let req2 = new ReconReq();
  req2.name = "hello-2";
  const r2 = await client.say(req2);
  console.log("after reconnect:", r2.text);

  let streamReq = new ReconReq();
  streamReq.name = "ok";
  let got: string[] = [];
  for await (const item of client.stream(streamReq)) got.push(item.text);
  console.log("stream after reconnect:", got.join(", "));
  console.log("tcp connections:", proxy.conns.load());

  client.close();
  stop.abort();
  await proxyTask;
  await srv;
}
// case: grpc_cancel_and_deadline_mid_stream
// expect: cancelled after: 2 code: 1
// expect: server saw cancel: true
// expect: deadline code: 4
// expect: after cancel unary: still-alive
import { message, service, GrpcContext, GrpcError, GrpcServer } from "std:grpc";

@message
class TickReq {
  delayMs: i64 = 0;
  label: string = "";
}

@message
class TickReply {
  text: string = "";
}

@service("cancel.Ticker")
interface Ticker {
  ping(req: TickReq): Promise<TickReply>;
  ticks(req: TickReq, ctx: GrpcContext): AsyncGenerator<TickReply>;
}

class TickerImpl {
  cancelledCount: shared<{ n: Atomic<i64> }>;

  constructor(cancelledCount: shared<{ n: Atomic<i64> }>) {
    this.cancelledCount = cancelledCount;
  }

  async ping(req: TickReq): Promise<TickReply> {
    let r = new TickReply();
    r.text = req.label;
    return r;
  }

  async *ticks(req: TickReq, ctx: GrpcContext): AsyncGenerator<TickReply> {
    for (let i: i64 = 0; i < 100; i++) {
      if (ctx.cancelled) {
        this.cancelledCount.n.add(1);
        return;
      }
      let r = new TickReply();
      r.text = "t-" + String(i);
      yield r;
      if (req.delayMs > 0) {
        try {
          await sleep(req.delayMs, ctx.signal.clone());
        } catch (_e) {
          this.cancelledCount.n.add(1);
          return;
        }
      }
    }
  }
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  const probe = shared({ n: new Atomic(0) });
  const server = new GrpcServer();
  server.add(tickerService(new TickerImpl(probe.clone())));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load());

  const client = new TickerClient(url);

  // 1. Cancel a live stream mid-flight with AbortSignal; verify RST_STREAM reaches server.
  const ctrl = new AbortController();
  let tReq = new TickReq();
  tReq.delayMs = 40;
  let seenCount: i64 = 0;
  let cancelCode: i64 = 0;
  try {
    for await (const _item of client.ticks(tReq, { signal: ctrl.signal })) {
      seenCount += 1;
      if (seenCount === 2) ctrl.abort();
    }
  } catch (e) {
    if (e instanceof GrpcError) cancelCode = e.code;
  }
  console.log("cancelled after:", seenCount, "code:", cancelCode);
  for (let i = 0; i < 100 && probe.n.load() === 0; i++) await sleep(10);
  console.log("server saw cancel:", probe.n.load() >= 1);

  // 2. Deadline expires mid-stream on the same client.
  let dlReq = new TickReq();
  dlReq.delayMs = 50;
  let dlCode: i64 = 0;
  try {
    for await (const _item of client.ticks(dlReq, { timeout: 110 })) {
    }
  } catch (e) {
    if (e instanceof GrpcError) dlCode = e.code;
  }
  console.log("deadline code:", dlCode);

  // 3. The shared HTTP/2 connection remains healthy for subsequent calls.
  let pReq = new TickReq();
  pReq.label = "still-alive";
  const pReply = await client.ping(pReq);
  console.log("after cancel unary:", pReply.text);

  client.close();
  stop.abort();
  await srv;
}
// case: grpc_oversized_message_and_early_break
// expect: oversized code: 8
// expect: oversized server saw reset: true
// expect: early break got: 2
// expect: early break server saw cancel: true
// expect: after break unary: ok-after-break
import { message, service, GrpcContext, GrpcError, GrpcServer } from "std:grpc";

@message
class GuardReq {
  label: string = "";
}

@message
class GuardReply {
  text: string = "";
}

@service("guard.Service")
interface GuardService {
  ping(req: GuardReq): Promise<GuardReply>;
  stream(req: GuardReq, ctx: GrpcContext): AsyncGenerator<GuardReply>;
}

class GuardServiceImpl {
  cancelled: shared<{ n: Atomic<i64> }>;

  constructor(cancelled: shared<{ n: Atomic<i64> }>) {
    this.cancelled = cancelled;
  }

  async ping(req: GuardReq): Promise<GuardReply> {
    let r = new GuardReply();
    r.text = req.label;
    return r;
  }

  async *stream(req: GuardReq, ctx: GrpcContext): AsyncGenerator<GuardReply> {
    for (let i: i64 = 0; i < 50; i++) {
      if (ctx.cancelled) {
        this.cancelled.n.add(1);
        return;
      }
      let r = new GuardReply();
      r.text = req.label + "-" + String(i);
      yield r;
      try {
        await sleep(25, ctx.signal.clone());
      } catch (_e) {
        this.cancelled.n.add(1);
        return;
      }
    }
  }
}

async function runOversizedServer(
  portOut: shared<{ port: Atomic<i64>; sawReset: Atomic<i64> }>,
  stop: AbortSignal,
): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  portOut.port.store(listener.port);
  try {
    const conn = await listener.accept(stop.clone());
    let buffer: u8[] = [];
    await Http2.more(conn, buffer, 24, stop);
    buffer = buffer.splice(24);
    const emptySettings: i64[] = [];
    await conn.write(Http2.settings(emptySettings), stop.clone());
    let gotReqEnd = false;
    while (!gotReqEnd && !stop.aborted) {
      await Http2.more(conn, buffer, 9, stop);
      const len = Http2.frameLength(buffer);
      await Http2.more(conn, buffer, 9 + len, stop);
      const f = Http2.take(buffer);
      if (f.kind === 4 && (f.flags & 1) === 0) {
        const empty: u8[] = [];
        await conn.write(Http2.frame(4, 1, 0, empty), stop.clone());
      } else if (
        (f.kind === 1 || f.kind === 0) &&
        f.id === 1 &&
        (f.flags & 1) !== 0
      ) {
        gotReqEnd = true;
      }
    }
    // Send response HEADERS followed by a DATA frame whose 5-byte gRPC prefix declares a 32 MiB message.
    let hblock: u8[] = [];
    Http2.putStatus(hblock, 200);
    Http2.putField(hblock, "content-type", "application/grpc");
    await conn.write(Http2.headers(1, hblock, false, 16384), stop.clone());
    const badPrefix: u8[] = [0, 2, 0, 0, 0, 1, 2];
    await conn.write(Http2.frame(0, 0, 1, badPrefix), stop.clone());
    // Wait for client's RST_STREAM(CANCEL) on stream 1.
    while (!stop.aborted) {
      await Http2.more(conn, buffer, 9, stop);
      const len = Http2.frameLength(buffer);
      await Http2.more(conn, buffer, 9 + len, stop);
      const f = Http2.take(buffer);
      if (f.kind === 3 && f.id === 1) {
        portOut.sawReset.store(1);
        break;
      }
    }
    conn.shutdown("both");
  } catch (_e) {}
}

async function main(): Promise<void> throws GrpcError | IoError | AbortError {
  // 1. Oversized 5-byte gRPC length prefix is rejected immediately with RESOURCE_EXHAUSTED (8).
  const badState = shared({ port: new Atomic(0), sawReset: new Atomic(0) });
  const badStop = new AbortController();
  const badTask = spawn(runOversizedServer(badState.clone(), badStop.signal));
  while (badState.port.load() === 0) await sleep(1);
  const badClient = new GuardServiceClient(
    "http://127.0.0.1:" + String(badState.port.load()),
  );
  let badCode: i64 = 0;
  const badReq = new GuardReq();
  try {
    for await (const _r of badClient.stream(badReq)) {
    }
  } catch (e) {
    if (e instanceof GrpcError) badCode = e.code;
  }
  for (let i = 0; i < 100 && badState.sawReset.load() === 0; i++)
    await sleep(5);
  console.log("oversized code:", badCode);
  console.log("oversized server saw reset:", badState.sawReset.load() === 1);
  badClient.close();
  badStop.abort();
  await badTask;

  // 2. Early `break` out of `for await` cancels the stream via RST_STREAM without breaking the connection.
  const probe = shared({ n: new Atomic(0) });
  const server = new GrpcServer();
  server.add(guardServiceService(new GuardServiceImpl(probe.clone())));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const srv = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: stop.signal,
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      server.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const client = new GuardServiceClient(
    "http://127.0.0.1:" + String(found.port.load()),
  );
  let sReq = new GuardReq();
  sReq.label = "early";
  let got: i64 = 0;
  for await (const _r of client.stream(sReq)) {
    got += 1;
    if (got === 2) break;
  }
  console.log("early break got:", got);
  for (let i = 0; i < 100 && probe.n.load() === 0; i++) await sleep(10);
  console.log("early break server saw cancel:", probe.n.load() >= 1);

  let pReq = new GuardReq();
  pReq.label = "ok-after-break";
  const pReply = await client.ping(pReq);
  console.log("after break unary:", pReply.text);

  client.close();
  stop.abort();
  await srv;
}
