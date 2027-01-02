// Pure-Fish distributed actor system: location-transparent ActorRef<Msg, Reply> over local
// in-process channel mailboxes or length-prefixed framed TCP connections, ActorNode with
// listen/connect/spawn/register/lookup, send (tell) and ask (request/reply with correlation IDs
// and timeouts), cross-node monitor/link supervision with heartbeats, down notifications, and
// restart policies.

export const DEFAULT_MAX_FRAME_BYTES: i64 = 1048576;
export const DEFAULT_ASK_TIMEOUT_MS: i64 = 5000;
export const DEFAULT_HANDSHAKE_TIMEOUT_MS: i64 = 5000;
export const DEFAULT_HEARTBEAT_INTERVAL_MS: i64 = 5000;
export const DEFAULT_HEARTBEAT_TIMEOUT_MS: i64 = 15000;
export const DEFAULT_MAILBOX_CAPACITY: i64 = 256;

export type ActorErrorCode =
  | "TIMEOUT"
  | "DISCONNECTED"
  | "AUTH_FAILED"
  | "ACTOR_NOT_FOUND"
  | "ACTOR_STOPPED"
  | "FRAME_TOO_LARGE"
  | "PROTOCOL_ERROR"
  | "HANDLER_ERROR"
  | "NODE_CLOSED"
  | "INVALID_ARGUMENT";

export class ActorError extends Error {
  readonly code: ActorErrorCode;
  constructor(code: ActorErrorCode, message: string) {
    super(message);
    this.name = "ActorError";
    this.code = code;
  }
}

export type DownReason =
  | "stopped"
  | "crashed"
  | "disconnected"
  | "node_closed"
  | "not_found";

export type DownEvent = {
  readonly actor: string;
  readonly nodeId: string;
  readonly reason: DownReason;
  readonly error: string;
};

export type RestartOn = "always" | "crash" | "never";

export type RestartPolicy = {
  maxRestarts?: i64;
  windowMs?: i64;
  backoffMs?: i64;
  restartOn?: RestartOn;
};

export type SpawnOptions = {
  mailboxCapacity?: i64;
  restartPolicy?: RestartPolicy;
  onDown?: (ev: DownEvent) => void;
};

export type ActorNodeOptions = {
  nodeId?: string;
  hostname?: string;
  port?: i64;
  authToken?: string;
  maxFrameBytes?: i64;
  handshakeTimeoutMs?: i64;
  heartbeatIntervalMs?: i64;
  heartbeatTimeoutMs?: i64;
  defaultAskTimeoutMs?: i64;
};

export type ConnectOptions = {
  authToken?: string;
  maxFrameBytes?: i64;
  heartbeatIntervalMs?: i64;
  heartbeatTimeoutMs?: i64;
  defaultAskTimeoutMs?: i64;
  connectTimeoutMs?: i64;
};

// Flat wire envelope encoded as UTF-8 JSON inside a 4-byte big-endian length-prefixed TCP frame.
export type WireFrame = {
  kind: string;
  nodeId: string;
  token: string;
  actor: string;
  correlationId: string;
  payload: string;
  error: string;
  reason: string;
};

export type FrameReadBuf = {
  bytes: u8[];
  at: usize;
};

type TaskCounter = shared<{ n: Atomic<i64> }>;
type SharedFlag = shared<{ v: Atomic<boolean> }>;
type SupervisorShared = shared<{
  stopped: Atomic<boolean>;
  restarts: Atomic<i64>;
}>;

function makeFrame(
  kind: string,
  nodeId: string = "",
  token: string = "",
  actor: string = "",
  correlationId: string = "",
  payload: string = "",
  error: string = "",
  reason: string = "",
): WireFrame {
  return {
    kind,
    nodeId,
    token,
    actor,
    correlationId,
    payload,
    error,
    reason,
  };
}

function isValidFrameKind(kind: string): boolean {
  return (
    kind === "hello" ||
    kind === "welcome" ||
    kind === "auth_error" ||
    kind === "send" ||
    kind === "ask" ||
    kind === "reply" ||
    kind === "reply_error" ||
    kind === "monitor" ||
    kind === "unmonitor" ||
    kind === "down" ||
    kind === "lookup" ||
    kind === "ping" ||
    kind === "pong"
  );
}

function parseDownReason(raw: string): DownReason {
  if (raw === "stopped") return "stopped";
  if (raw === "crashed") return "crashed";
  if (raw === "disconnected") return "disconnected";
  if (raw === "node_closed") return "node_closed";
  if (raw === "not_found") return "not_found";
  return "disconnected";
}

function parseErrorCode(raw: string): ActorErrorCode {
  if (raw === "TIMEOUT") return "TIMEOUT";
  if (raw === "DISCONNECTED") return "DISCONNECTED";
  if (raw === "AUTH_FAILED") return "AUTH_FAILED";
  if (raw === "ACTOR_NOT_FOUND") return "ACTOR_NOT_FOUND";
  if (raw === "ACTOR_STOPPED") return "ACTOR_STOPPED";
  if (raw === "FRAME_TOO_LARGE") return "FRAME_TOO_LARGE";
  if (raw === "PROTOCOL_ERROR") return "PROTOCOL_ERROR";
  if (raw === "HANDLER_ERROR") return "HANDLER_ERROR";
  if (raw === "NODE_CLOSED") return "NODE_CLOSED";
  if (raw === "INVALID_ARGUMENT") return "INVALID_ARGUMENT";
  return "HANDLER_ERROR";
}

function validateRestartPolicy(
  maxRestarts: i64,
  windowMs: i64,
  backoffMs: i64,
): void throws ActorError {
  if (maxRestarts < 0)
    throw new ActorError(
      "INVALID_ARGUMENT",
      "maxRestarts must be 0 or greater",
    );
  if (windowMs <= 0)
    throw new ActorError("INVALID_ARGUMENT", "windowMs must be positive");
  if (backoffMs < 0)
    throw new ActorError("INVALID_ARGUMENT", "backoffMs must be 0 or greater");
}

// Constant-time string comparison over UTF-8 bytes for auth token verification.
function constantTimeTokenEqual(expected: string, actual: string): boolean {
  const a = new TextEncoder().encode(expected);
  const b = new TextEncoder().encode(actual);
  let diff: i64 = (a.length as i64) ^ (b.length as i64);
  const maxLen = a.length > b.length ? a.length : b.length;
  for (let i: usize = 0; i < maxLen; i++) {
    const ab: i64 = i < a.length ? (a[i] as i64) : 0;
    const bb: i64 = i < b.length ? (b[i] as i64) : 0;
    diff = diff | (ab ^ bb);
  }
  return diff === 0;
}

export function encodeFrame(
  frame: Ref<WireFrame>,
  maxFrameBytes: i64 = DEFAULT_MAX_FRAME_BYTES,
): u8[] throws ActorError {
  if (maxFrameBytes <= 0)
    throw new ActorError(
      "INVALID_ARGUMENT",
      "maxFrameBytes must be positive",
    );
  const json = JSON.stringify(frame);
  const body = new TextEncoder().encode(json);
  const len = body.length as i64;
  if (len <= 0 || len > maxFrameBytes)
    throw new ActorError(
      "FRAME_TOO_LARGE",
      "frame size " +
        String(len) +
        " exceeds limit " +
        String(maxFrameBytes),
    );
  let out: u8[] = [];
  out.reserve(len + 4);
  out.push(((len >> 24) & 255) as u8);
  out.push(((len >> 16) & 255) as u8);
  out.push(((len >> 8) & 255) as u8);
  out.push((len & 255) as u8);
  for (let i: usize = 0; i < body.length; i++) out.push(body[i]);
  return out;
}

export function decodeFramePayload(
  bytes: Ref<u8[]>,
  maxFrameBytes: i64 = DEFAULT_MAX_FRAME_BYTES,
): WireFrame throws ActorError {
  const len = bytes.length as i64;
  if (len <= 0)
    throw new ActorError("PROTOCOL_ERROR", "empty actor frame payload");
  if (len > maxFrameBytes)
    throw new ActorError(
      "FRAME_TOO_LARGE",
      "frame size " +
        String(len) +
        " exceeds limit " +
        String(maxFrameBytes),
    );
  const text = new TextDecoder().decode(bytes);
  let frame: WireFrame;
  try {
    frame = JSON.parse<WireFrame>(text);
  } catch (e) {
    throw new ActorError(
      "PROTOCOL_ERROR",
      "malformed actor frame JSON: " + e.message,
    );
  }
  if (!isValidFrameKind(frame.kind))
    throw new ActorError(
      "PROTOCOL_ERROR",
      "unknown actor frame kind: " + frame.kind,
    );
  return frame;
}

function compactFrameBuf(buf: Mut<FrameReadBuf>): void {
  if (buf.at === buf.bytes.length) {
    buf.bytes = [];
    buf.at = 0;
  } else if (buf.at >= 65536 && buf.at * 2 >= buf.bytes.length) {
    buf.bytes = buf.bytes.slice(buf.at as i64);
    buf.at = 0;
  }
}

async function readExactBytes(
  stream: Ref<TcpStream>,
  buf: Mut<FrameReadBuf>,
  need: i64,
): Promise<u8[] | null> throws ActorError {
  while ((buf.bytes.length as i64) - (buf.at as i64) < need) {
    let chunk: u8[];
    try {
      chunk = await stream.read(65536);
    } catch (e) {
      throw new ActorError("DISCONNECTED", "socket read failed: " + e.message);
    }
    if (chunk.length === 0) {
      if ((buf.bytes.length as i64) === (buf.at as i64)) return null;
      throw new ActorError("PROTOCOL_ERROR", "truncated actor frame");
    }
    for (let i: usize = 0; i < chunk.length; i++) buf.bytes.push(chunk[i]);
  }
  const start = buf.at as i64;
  const out = buf.bytes.slice(start, start + need);
  buf.at = (start + need) as usize;
  compactFrameBuf(buf);
  return out;
}

export async function readFrame(
  stream: Ref<TcpStream>,
  buf: Mut<FrameReadBuf>,
  maxFrameBytes: i64 = DEFAULT_MAX_FRAME_BYTES,
): Promise<WireFrame | null> throws ActorError {
  const header = await readExactBytes(stream, buf, 4);
  if (header === null) return null;
  const len: i64 =
    ((header[0] as i64) << 24) |
    ((header[1] as i64) << 16) |
    ((header[2] as i64) << 8) |
    (header[3] as i64);
  if (len <= 0)
    throw new ActorError(
      "PROTOCOL_ERROR",
      "invalid actor frame length: " + String(len),
    );
  if (len > maxFrameBytes)
    throw new ActorError(
      "FRAME_TOO_LARGE",
      "frame length " +
        String(len) +
        " exceeds limit " +
        String(maxFrameBytes),
    );
  const payload = await readExactBytes(stream, buf, len);
  if (payload === null)
    throw new ActorError("PROTOCOL_ERROR", "unexpected EOF in actor frame");
  return decodeFramePayload(payload, maxFrameBytes);
}

// Timeout helper avoiding throws inside Promise.race.
class ActorExpired {}

async function actorExpire(ms: i64): Promise<ActorExpired> {
  await sleep(ms);
  return new ActorExpired();
}

async function recvReply(
  ch: Channel<MailboxReply>,
): Promise<{ reply: MailboxReply | null }> {
  const reply = await ch.receive();
  return { reply };
}

async function recvDown(
  ch: Channel<DownEvent>,
): Promise<{ event: DownEvent | null }> {
  const event = await ch.receive();
  return { event };
}

async function connectTcpNoThrow(
  host: string,
  port: i64,
): Promise<{ stream: TcpStream | null; error: string }> {
  try {
    const stream = await TcpStream.connect(host, port);
    return { stream, error: "" };
  } catch (e) {
    return { stream: null, error: e.message };
  }
}

function trySetSocketTimeouts(stream: Ref<TcpStream>, ms: i64): void {
  try {
    stream.setReadTimeout(ms);
    stream.setWriteTimeout(ms);
  } catch (_e) {}
}

// Non-panicking bounded enqueue helpers that avoid TOCTOU panics when a channel closes concurrently.
async function safeSendBytes(
  ch: Ref<Channel<u8[]>>,
  closed: Ref<Atomic<boolean>>,
  bytes: u8[],
): Promise<boolean> {
  let pending = bytes;
  while (true) {
    if (closed.load() || ch.isClosed) return false;
    const back = ch.trySend(pending);
    if (back === null) return true;
    pending = back;
    if (closed.load() || ch.isClosed) return false;
    await sleep(1);
  }
}

async function safeSendBytesCh(
  ch: Ref<Channel<u8[]>>,
  bytes: u8[],
): Promise<boolean> {
  let pending = bytes;
  while (true) {
    if (ch.isClosed) return false;
    const back = ch.trySend(pending);
    if (back === null) return true;
    pending = back;
    if (ch.isClosed) return false;
    await sleep(1);
  }
}

async function safeSendEnvelope(
  ch: Ref<Channel<MailboxEnvelope>>,
  stopped: Ref<Atomic<boolean>>,
  payload: string,
  reply: Channel<MailboxReply> | null,
): Promise<boolean> {
  let curPayload = payload;
  let curReply = reply;
  while (true) {
    if (stopped.load() || ch.isClosed) return false;
    const back = ch.trySend({ payload: curPayload, reply: curReply });
    if (back === null) return true;
    curPayload = back.payload;
    curReply = back.reply;
    if (stopped.load() || ch.isClosed) return false;
    await sleep(1);
  }
}

type MailboxReply = {
  ok: boolean;
  payload: string;
  errorCode: string;
  error: string;
};

type MailboxEnvelope = {
  payload: string;
  reply: Channel<MailboxReply> | null;
};

type MonitorEntry = {
  id: string;
  ch: Channel<DownEvent>;
  onDown: ((ev: DownEvent) => void) | null;
};

type RawActorHandler = (
  rawPayload: string,
) => Promise<string> throws ActorError;

type LocalActorState = {
  name: string;
  nodeId: string;
  inbox: Channel<MailboxEnvelope>;
  stopped: Atomic<boolean>;
  crashed: Atomic<boolean>;
  crashMessage: Lock<string[]>;
  inFlight: Lock<Channel<MailboxReply>[]>;
  monitors: Lock<MonitorEntry[]>;
  restarts: Atomic<i64>;
};

function notifyLocalMonitors(
  actor: Ref<shared<LocalActorState>>,
  reason: DownReason,
  error: string,
  closeChannels: boolean,
): void {
  const ev: DownEvent = {
    actor: actor.name.clone(),
    nodeId: actor.nodeId.clone(),
    reason,
    error,
  };
  const entries = actor.monitors.update((list) => {
    let copy: MonitorEntry[] = [];
    for (let i: usize = 0; i < list.length; i++) {
      copy.push({
        id: list[i].id.clone(),
        ch: list[i].ch.clone(),
        onDown: list[i].onDown !== null ? list[i].onDown!.clone() : null,
      });
    }
    if (closeChannels) list.length = 0;
    return copy;
  });
  let remaining = entries;
  while (remaining.length > 0) {
    const entry = remaining.pop()!;
    entry.ch.trySend({
      actor: ev.actor.clone(),
      nodeId: ev.nodeId.clone(),
      reason: ev.reason,
      error: ev.error.clone(),
    });
    if (entry.onDown !== null) {
      const cb = entry.onDown!;
      cb({
        actor: ev.actor.clone(),
        nodeId: ev.nodeId.clone(),
        reason: ev.reason,
        error: ev.error.clone(),
      });
    }
    if (closeChannels) entry.ch.close();
  }
}

function failInFlight(
  actor: Ref<shared<LocalActorState>>,
  code: ActorErrorCode,
  message: string,
): void {
  const waiting = actor.inFlight.update((list) => {
    let out: Channel<MailboxReply>[] = [];
    while (list.length > 0) {
      const ch = list.pop();
      if (ch !== undefined) out.push(ch);
    }
    return out;
  });
  for (let i: usize = 0; i < waiting.length; i++) {
    waiting[i].trySend({
      ok: false,
      payload: "",
      errorCode: code,
      error: message.clone(),
    });
    waiting[i].close();
  }
}

function drainInbox(
  actor: Ref<shared<LocalActorState>>,
  code: ActorErrorCode,
  message: string,
): void {
  while (true) {
    const env = actor.inbox.tryReceive();
    if (env === null) break;
    if (env!.reply !== null) {
      const ch = env!.reply!;
      ch.trySend({
        ok: false,
        payload: "",
        errorCode: code,
        error: message.clone(),
      });
      ch.close();
    }
  }
}

function addLocalMonitor(
  actor: Ref<shared<LocalActorState>>,
  id: string,
  onDown: ((ev: DownEvent) => void) | null,
): Channel<DownEvent> {
  const ch = new Channel<DownEvent>(8);
  if (actor.stopped.load()) {
    const ev: DownEvent = {
      actor: actor.name.clone(),
      nodeId: actor.nodeId.clone(),
      reason: "stopped",
      error: "actor already stopped",
    };
    ch.trySend({
      actor: ev.actor.clone(),
      nodeId: ev.nodeId.clone(),
      reason: ev.reason,
      error: ev.error.clone(),
    });
    if (onDown !== null) {
      onDown(ev);
    }
    ch.close();
    return ch;
  }
  const kept = ch.clone();
  actor.monitors.update((list) => {
    list.push({ id: id.clone(), ch: kept.clone(), onDown });
  });
  return ch;
}

function removeLocalMonitor(
  actor: Ref<shared<LocalActorState>>,
  id: string,
): void {
  actor.monitors.update((list) => {
    for (let i = (list.length as i64) - 1; i >= 0; i--) {
      if (list[i as usize].id === id) {
        list[i as usize].ch.close();
        list.splice(i, 1);
      }
    }
  });
}

async function runActorIncarnation(
  actor: shared<LocalActorState>,
  handler: RawActorHandler,
): Promise<void> {
  while (true) {
    if (actor.stopped.load()) break;
    const env = await actor.inbox.receive();
    if (env === null) break;
    if (env.reply !== null) {
      const rch = env.reply!.clone();
      actor.inFlight.update((list) => {
        list.push(rch.clone());
      });
    }
    let failed = false;
    let errCode = "HANDLER_ERROR";
    let errMsg = "";
    let resultPayload = "";
    try {
      resultPayload = await handler(env.payload);
    } catch (e) {
      failed = true;
      errCode = e.code;
      errMsg = e.message;
    }
    if (env.reply !== null) {
      actor.inFlight.update((list) => {
        list.length = 0;
      });
      if (failed) {
        env.reply!.trySend({
          ok: false,
          payload: "",
          errorCode: errCode.clone(),
          error: errMsg.clone(),
        });
      } else {
        env.reply!.trySend({
          ok: true,
          payload: resultPayload,
          errorCode: "",
          error: "",
        });
      }
      env.reply!.close();
    }
    if (failed && errCode === "HANDLER_ERROR") {
      actor.crashed.store(true);
      actor.crashMessage.update((m) => {
        m.length = 0;
        m.push(errMsg.clone());
      });
      break;
    }
  }
}

async function actorSupervisorLoop(
  actor: shared<LocalActorState>,
  factory: () => RawActorHandler,
  maxRestarts: i64,
  windowMs: i64,
  backoffMs: i64,
  restartOn: RestartOn,
  tasks: TaskCounter,
): Promise<void> {
  let restartTimes: i64[] = [];
  try {
    while (true) {
      if (actor.stopped.load()) break;
      actor.crashed.store(false);
      actor.crashMessage.update((m) => {
        m.length = 0;
      });
      const handler = factory();
      let panicked = false;
      let panicMsg = "";
      try {
        await spawn(runActorIncarnation(actor.clone(), handler)).join();
      } catch (e) {
        panicked = true;
        panicMsg = e.message;
      }
      const crashed = panicked || actor.crashed.load();
      if (panicked) {
        failInFlight(actor, "HANDLER_ERROR", panicMsg.clone());
      }
      if (actor.stopped.load()) {
        failInFlight(actor, "ACTOR_STOPPED", "actor stopped");
        drainInbox(actor, "ACTOR_STOPPED", "actor stopped");
        notifyLocalMonitors(actor, "stopped", "", true);
        break;
      }
      if (!crashed) {
        if (restartOn === "always") {
          const now = Date.now();
          let fresh: i64[] = [];
          for (let i: usize = 0; i < restartTimes.length; i++) {
            if (now - restartTimes[i] <= windowMs) fresh.push(restartTimes[i]);
          }
          restartTimes = fresh;
          if ((restartTimes.length as i64) < maxRestarts) {
            restartTimes.push(now);
            actor.restarts.add(1);
            notifyLocalMonitors(actor, "stopped", "", false);
            if (backoffMs > 0) await sleep(backoffMs);
            continue;
          }
        }
        actor.stopped.store(true);
        actor.inbox.close();
        drainInbox(actor, "ACTOR_STOPPED", "actor stopped");
        notifyLocalMonitors(actor, "stopped", "", true);
        break;
      }
      const errText = panicked
        ? panicMsg
        : actor.crashMessage.update((m) =>
            m.length > 0 ? m[0].clone() : "actor crashed",
          );
      const now = Date.now();
      let recent: i64[] = [];
      for (let i: usize = 0; i < restartTimes.length; i++) {
        if (now - restartTimes[i] <= windowMs) recent.push(restartTimes[i]);
      }
      restartTimes = recent;
      const canRestart =
        restartOn !== "never" && (restartTimes.length as i64) < maxRestarts;
      if (canRestart) {
        restartTimes.push(now);
        actor.restarts.add(1);
        notifyLocalMonitors(actor, "crashed", errText.clone(), false);
        if (backoffMs > 0) await sleep(backoffMs);
        continue;
      }
      actor.stopped.store(true);
      actor.inbox.close();
      failInFlight(actor, "ACTOR_STOPPED", errText.clone());
      drainInbox(actor, "ACTOR_STOPPED", errText.clone());
      notifyLocalMonitors(actor, "crashed", errText, true);
      break;
    }
  } finally {
    tasks.n.sub(1);
  }
}

type PendingEntry = {
  id: string;
  ch: Channel<MailboxReply>;
};

type RemoteMonitorEntry = {
  id: string;
  actor: string;
  ch: Channel<DownEvent>;
};

type PeerState = {
  peerId: i64;
  localNodeId: string;
  remoteNodeId: string;
  host: string;
  port: i64;
  maxFrameBytes: i64;
  heartbeatIntervalMs: i64;
  heartbeatTimeoutMs: i64;
  defaultAskTimeoutMs: i64;
  stream: TcpStream;
  outbound: Channel<u8[]>;
  closed: Atomic<boolean>;
  nextId: Atomic<i64>;
  activeTasks: Atomic<i64>;
  pending: Lock<PendingEntry[]>;
  monitors: Lock<RemoteMonitorEntry[]>;
  lastPongMs: Atomic<i64>;
};

type PeerRegistry = shared<{ list: Lock<shared<PeerState>[]> }>;

function failPeerState(
  state: Ref<shared<PeerState>>,
  reason: DownReason,
  error: string,
): void {
  const already = state.closed.exchange(true);
  state.outbound.close();
  state.stream.shutdown("both");
  const pending = state.pending.update((list) => {
    let copy: PendingEntry[] = [];
    while (list.length > 0) {
      const p = list.pop();
      if (p !== undefined) copy.push(p);
    }
    return copy;
  });
  for (let i: usize = 0; i < pending.length; i++) {
    pending[i].ch.trySend({
      ok: false,
      payload: "",
      errorCode: "DISCONNECTED",
      error: error.clone(),
    });
    pending[i].ch.close();
  }
  const mons = state.monitors.update((list) => {
    let copy: RemoteMonitorEntry[] = [];
    while (list.length > 0) {
      const m = list.pop();
      if (m !== undefined) copy.push(m);
    }
    return copy;
  });
  if (!already || mons.length > 0) {
    for (let i: usize = 0; i < mons.length; i++) {
      const m = mons[i].clone();
      m.ch.trySend({
        actor: m.actor.clone(),
        nodeId: state.remoteNodeId.clone(),
        reason,
        error: error.clone(),
      });
      m.ch.close();
    }
  }
}

async function peerWriterLoop(state: shared<PeerState>): Promise<void> {
  try {
    while (true) {
      const bytes = await state.outbound.receive();
      if (bytes === null) break;
      try {
        await state.stream.write(bytes);
      } catch (e) {
        failPeerState(state, "disconnected", "write failed: " + e.message);
        break;
      }
    }
  } finally {
    state.activeTasks.sub(1);
  }
}

async function peerReaderLoop(
  state: shared<PeerState>,
  initialBuf: FrameReadBuf,
): Promise<void> {
  let buf = initialBuf;
  try {
    while (true) {
      if (state.closed.load()) break;
      let frame: WireFrame | null = null;
      try {
        frame = await readFrame(state.stream, buf, state.maxFrameBytes);
      } catch (e) {
        failPeerState(state, "disconnected", e.message);
        break;
      }
      if (frame === null) {
        failPeerState(state, "disconnected", "remote peer closed connection");
        break;
      }
      const f = frame!;
      if (f.kind === "reply" || f.kind === "reply_error") {
        const ch = state.pending.update(
          (list): Channel<MailboxReply> | null => {
            for (let i = (list.length as i64) - 1; i >= 0; i--) {
              if (list[i as usize].id === f.correlationId) {
                const found = list[i as usize].ch.clone();
                list.splice(i, 1);
                return found;
              }
            }
            return null;
          },
        );
        if (ch !== null) {
          if (f.kind === "reply") {
            ch!.trySend({
              ok: true,
              payload: f.payload.clone(),
              errorCode: "",
              error: "",
            });
          } else {
            ch!.trySend({
              ok: false,
              payload: "",
              errorCode:
                f.reason.length > 0 ? f.reason.clone() : "HANDLER_ERROR",
              error: f.error.clone(),
            });
          }
          ch!.close();
        }
      } else if (f.kind === "down") {
        const target = state.monitors.update(
          (list): { ch: Channel<DownEvent>; actor: string } | null => {
            for (let i = (list.length as i64) - 1; i >= 0; i--) {
              if (list[i as usize].id === f.correlationId) {
                return {
                  ch: list[i as usize].ch.clone(),
                  actor: list[i as usize].actor.clone(),
                };
              }
            }
            return null;
          },
        );
        if (target !== null) {
          const reason = parseDownReason(f.reason);
          target!.ch.trySend({
            actor:
              f.actor.length > 0 ? f.actor.clone() : target!.actor.clone(),
            nodeId: state.remoteNodeId.clone(),
            reason,
            error: f.error.clone(),
          });
        }
      } else if (f.kind === "pong") {
        state.lastPongMs.store(Date.now());
        const ch = state.pending.update(
          (list): Channel<MailboxReply> | null => {
            for (let i = (list.length as i64) - 1; i >= 0; i--) {
              if (list[i as usize].id === f.correlationId) {
                const found = list[i as usize].ch.clone();
                list.splice(i, 1);
                return found;
              }
            }
            return null;
          },
        );
        if (ch !== null) {
          ch!.trySend({
            ok: true,
            payload: "pong",
            errorCode: "",
            error: "",
          });
          ch!.close();
        }
      } else if (f.kind === "ping") {
        try {
          const pong = encodeFrame(
            makeFrame(
              "pong",
              state.localNodeId.clone(),
              "",
              "",
              f.correlationId.clone(),
            ),
            state.maxFrameBytes,
          );
          state.outbound.trySend(pong);
        } catch (_e) {}
      }
    }
  } finally {
    state.activeTasks.sub(1);
  }
}

async function peerHeartbeatLoop(state: shared<PeerState>): Promise<void> {
  const interval = state.heartbeatIntervalMs;
  const timeout = state.heartbeatTimeoutMs;
  try {
    while (true) {
      if (state.closed.load()) break;
      let slept: i64 = 0;
      while (slept < interval && !state.closed.load()) {
        const step: i64 = interval - slept > 50 ? 50 : interval - slept;
        await sleep(step);
        slept += step;
      }
      if (state.closed.load()) break;
      const elapsed = Date.now() - state.lastPongMs.load();
      if (elapsed > timeout) {
        failPeerState(state, "disconnected", "heartbeat timeout");
        break;
      }
      const cid = "hb-" + String(state.nextId.add(1));
      try {
        const ping = encodeFrame(
          makeFrame("ping", state.localNodeId.clone(), "", "", cid),
          state.maxFrameBytes,
        );
        state.outbound.trySend(ping);
      } catch (_e) {
        failPeerState(state, "disconnected", "heartbeat send failed");
        break;
      }
    }
  } finally {
    state.activeTasks.sub(1);
  }
}

export class MonitorHandle {
  readonly id: string;
  readonly actor: string;
  readonly nodeId: string;
  #ch: Channel<DownEvent>;
  #local: shared<LocalActorState> | null;
  #peer: shared<PeerState> | null;
  #extraStops: Lock<Channel<boolean>[]>;
  #cancelled: SharedFlag;

  constructor(
    id: string,
    actor: string,
    nodeId: string,
    ch: Channel<DownEvent>,
    local: shared<LocalActorState> | null,
    peer: shared<PeerState> | null,
  ) {
    this.id = id;
    this.actor = actor;
    this.nodeId = nodeId;
    this.#ch = ch;
    this.#local = local;
    this.#peer = peer;
    this.#extraStops = new Lock<Channel<boolean>[]>([]);
    this.#cancelled = shared({ v: new Atomic<boolean>(false) });
  }

  attachStop(stopCh: Channel<boolean>): void {
    if (this.#cancelled.v.load()) {
      stopCh.close();
      return;
    }
    this.#extraStops.update((list) => {
      list.push(stopCh.clone());
    });
  }

  channel(): Channel<DownEvent> {
    return this.#ch.clone();
  }

  async next(): Promise<DownEvent | null> {
    return await this.#ch.receive();
  }

  async wait(
    timeoutMs: i64 = DEFAULT_ASK_TIMEOUT_MS,
  ): Promise<DownEvent> throws ActorError {
    if (timeoutMs <= 0)
      throw new ActorError("INVALID_ARGUMENT", "timeoutMs must be positive");
    const r = await Promise.race([
      recvDown(this.#ch.clone()),
      actorExpire(timeoutMs),
    ]);
    if (r instanceof ActorExpired)
      throw new ActorError(
        "TIMEOUT",
        "timed out waiting for down event on actor " + this.actor,
      );
    if (r.event === null)
      throw new ActorError("DISCONNECTED", "monitor channel closed");
    return r.event!;
  }

  #teardown(): void {
    if (this.#cancelled.v.exchange(true)) return;
    const extras = this.#extraStops.update((list) => {
      let copy: Channel<boolean>[] = [];
      while (list.length > 0) {
        const c = list.pop();
        if (c !== undefined) copy.push(c);
      }
      return copy;
    });
    for (let i: usize = 0; i < extras.length; i++) {
      extras[i].close();
    }
    if (this.#local !== null) {
      const loc = this.#local!.clone();
      removeLocalMonitor(loc, this.id);
    }
    if (this.#peer !== null) {
      const p = this.#peer!.clone();
      p.monitors.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === this.id) {
            list[i as usize].ch.close();
            list.splice(i, 1);
          }
        }
      });
      if (!p.closed.load()) {
        try {
          const bytes = encodeFrame(
            makeFrame(
              "unmonitor",
              p.localNodeId.clone(),
              "",
              this.actor.clone(),
              this.id.clone(),
            ),
            p.maxFrameBytes,
          );
          p.outbound.trySend(bytes);
        } catch (_e) {}
      }
    }
    this.#ch.close();
  }

  async cancel(): Promise<void> {
    this.#teardown();
  }

  [Symbol.dispose](): void {
    this.#teardown();
  }
}

export class ActorRef<Msg, Reply = string> {
  readonly name: string;
  readonly nodeId: string;
  readonly isLocal: boolean;
  #local: shared<LocalActorState> | null;
  #peer: shared<PeerState> | null;
  #defaultTimeoutMs: i64;
  #monitorCounter: TaskCounter;

  constructor(
    name: string,
    nodeId: string,
    isLocal: boolean,
    local: shared<LocalActorState> | null,
    peer: shared<PeerState> | null,
    defaultTimeoutMs: i64,
  ) {
    this.name = name;
    this.nodeId = nodeId;
    this.isLocal = isLocal;
    this.#local = local;
    this.#peer = peer;
    this.#defaultTimeoutMs = defaultTimeoutMs;
    this.#monitorCounter = shared({ n: new Atomic<i64>(0) });
  }

  async send(msg: Msg): Promise<void> throws ActorError {
    const raw = JSON.stringify(msg);
    if (this.isLocal) {
      const local = this.#local!.clone();
      const ok = await safeSendEnvelope(local.inbox, local.stopped, raw, null);
      if (!ok)
        throw new ActorError(
          "ACTOR_STOPPED",
          "actor " + this.name + " is stopped",
        );
      return;
    }
    const peer = this.#peer!.clone();
    if (peer.closed.load())
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    const frame = makeFrame(
      "send",
      peer.localNodeId.clone(),
      "",
      this.name.clone(),
      "",
      raw,
    );
    const bytes = encodeFrame(frame, peer.maxFrameBytes);
    const ok = await safeSendBytes(peer.outbound, peer.closed, bytes);
    if (!ok)
      throw new ActorError("DISCONNECTED", "peer connection is closed");
  }

  async ask(msg: Msg, timeoutMs: i64 = 0): Promise<Reply> throws ActorError {
    const effectiveTimeout =
      timeoutMs > 0 ? timeoutMs : this.#defaultTimeoutMs;
    if (effectiveTimeout <= 0)
      throw new ActorError("INVALID_ARGUMENT", "timeoutMs must be positive");
    const raw = JSON.stringify(msg);
    if (this.isLocal) {
      const local = this.#local!.clone();
      const replyCh = new Channel<MailboxReply>(1);
      const ok = await safeSendEnvelope(
        local.inbox,
        local.stopped,
        raw,
        replyCh.clone(),
      );
      if (!ok)
        throw new ActorError(
          "ACTOR_STOPPED",
          "actor " + this.name + " is stopped",
        );
      const r = await Promise.race([
        recvReply(replyCh),
        actorExpire(effectiveTimeout),
      ]);
      if (r instanceof ActorExpired)
        throw new ActorError(
          "TIMEOUT",
          "ask to actor " +
            this.name +
            " timed out after " +
            String(effectiveTimeout) +
            "ms",
        );
      if (r.reply === null)
        throw new ActorError(
          "ACTOR_STOPPED",
          "actor " + this.name + " closed before replying",
        );
      const rep = r.reply!;
      if (!rep.ok)
        throw new ActorError(parseErrorCode(rep.errorCode), rep.error);
      try {
        return JSON.parse<Reply>(rep.payload);
      } catch (e) {
        throw new ActorError(
          "PROTOCOL_ERROR",
          "failed to decode reply from actor " + this.name + ": " + e.message,
        );
      }
    }
    const peer = this.#peer!.clone();
    if (peer.closed.load())
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    const cid = "ask-" + String(peer.nextId.add(1));
    const frame = makeFrame(
      "ask",
      peer.localNodeId.clone(),
      "",
      this.name.clone(),
      cid.clone(),
      raw,
    );
    // Encode before registering pending entry so FRAME_TOO_LARGE never leaks pending.
    const bytes = encodeFrame(frame, peer.maxFrameBytes);
    const replyCh = new Channel<MailboxReply>(1);
    const keptCh = replyCh.clone();
    peer.pending.update((list) => {
      list.push({ id: cid.clone(), ch: keptCh.clone() });
    });
    const sent = await safeSendBytes(peer.outbound, peer.closed, bytes);
    if (!sent) {
      peer.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    }
    const r = await Promise.race([
      recvReply(replyCh),
      actorExpire(effectiveTimeout),
    ]);
    if (r instanceof ActorExpired) {
      peer.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      throw new ActorError(
        "TIMEOUT",
        "ask to remote actor " +
          this.name +
          " timed out after " +
          String(effectiveTimeout) +
          "ms",
      );
    }
    if (r.reply === null)
      throw new ActorError(
        "DISCONNECTED",
        "peer closed before replying to actor " + this.name,
      );
    const rep = r.reply!;
    if (!rep.ok)
      throw new ActorError(parseErrorCode(rep.errorCode), rep.error);
    try {
      return JSON.parse<Reply>(rep.payload);
    } catch (e) {
      throw new ActorError(
        "PROTOCOL_ERROR",
        "failed to decode remote reply from " + this.name + ": " + e.message,
      );
    }
  }

  async monitor(): Promise<MonitorHandle> throws ActorError {
    if (this.isLocal) {
      const local = this.#local!.clone();
      const id = "lmon-" + String(this.#monitorCounter.n.add(1));
      const ch = addLocalMonitor(local, id.clone(), null);
      return new MonitorHandle(
        id,
        this.name.clone(),
        this.nodeId.clone(),
        ch,
        local.clone(),
        null,
      );
    }
    const peer = this.#peer!.clone();
    if (peer.closed.load())
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    const id = "rmon-" + String(peer.nextId.add(1));
    // Encode before registering monitor entry so FRAME_TOO_LARGE never leaks monitors.
    const bytes = encodeFrame(
      makeFrame(
        "monitor",
        peer.localNodeId.clone(),
        "",
        this.name.clone(),
        id.clone(),
      ),
      peer.maxFrameBytes,
    );
    const ch = new Channel<DownEvent>(8);
    const keptCh = ch.clone();
    peer.monitors.update((list) => {
      list.push({
        id: id.clone(),
        actor: this.name.clone(),
        ch: keptCh.clone(),
      });
    });
    const sent = await safeSendBytes(peer.outbound, peer.closed, bytes);
    if (!sent) {
      peer.monitors.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === id) {
            list[i as usize].ch.close();
            list.splice(i, 1);
          }
        }
      });
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    }
    return new MonitorHandle(
      id,
      this.name.clone(),
      this.nodeId.clone(),
      ch,
      null,
      peer.clone(),
    );
  }
}

export class PeerConnection {
  readonly remoteNodeId: string;
  readonly host: string;
  readonly port: i64;
  #state: shared<PeerState>;
  #registry: PeerRegistry;

  constructor(state: shared<PeerState>, registry: PeerRegistry) {
    this.remoteNodeId = state.remoteNodeId.clone();
    this.host = state.host.clone();
    this.port = state.port;
    this.#state = state;
    this.#registry = registry;
  }

  isConnected(): boolean {
    return !this.#state.closed.load();
  }

  ref<Msg, Reply = string>(actorName: string): ActorRef<Msg, Reply> {
    return new ActorRef<Msg, Reply>(
      actorName,
      this.remoteNodeId.clone(),
      false,
      null,
      this.#state.clone(),
      this.#state.defaultAskTimeoutMs,
    );
  }

  async lookup<Msg, Reply = string>(
    actorName: string,
    timeoutMs: i64 = 0,
  ): Promise<ActorRef<Msg, Reply> | null> throws ActorError {
    if (this.#state.closed.load())
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    const effectiveTimeout =
      timeoutMs > 0 ? timeoutMs : this.#state.defaultAskTimeoutMs;
    const cid = "lookup-" + String(this.#state.nextId.add(1));
    // Encode before inserting into pending so FRAME_TOO_LARGE never leaks pending.
    const bytes = encodeFrame(
      makeFrame(
        "lookup",
        this.#state.localNodeId.clone(),
        "",
        actorName.clone(),
        cid.clone(),
      ),
      this.#state.maxFrameBytes,
    );
    const replyCh = new Channel<MailboxReply>(1);
    const keptCh = replyCh.clone();
    this.#state.pending.update((list) => {
      list.push({ id: cid.clone(), ch: keptCh.clone() });
    });
    const sent = await safeSendBytes(
      this.#state.outbound,
      this.#state.closed,
      bytes,
    );
    if (!sent) {
      this.#state.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      throw new ActorError("DISCONNECTED", "peer connection is closed");
    }
    const r = await Promise.race([
      recvReply(replyCh),
      actorExpire(effectiveTimeout),
    ]);
    if (r instanceof ActorExpired) {
      this.#state.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      throw new ActorError("TIMEOUT", "lookup timed out");
    }
    if (r.reply === null || !r.reply!.ok) return null;
    if (r.reply!.payload !== "true") return null;
    return this.ref<Msg, Reply>(actorName);
  }

  async ping(timeoutMs: i64 = 0): Promise<boolean> {
    if (this.#state.closed.load()) return false;
    const effectiveTimeout =
      timeoutMs > 0 ? timeoutMs : this.#state.defaultAskTimeoutMs;
    const cid = "ping-" + String(this.#state.nextId.add(1));
    let bytes: u8[];
    try {
      bytes = encodeFrame(
        makeFrame(
          "ping",
          this.#state.localNodeId.clone(),
          "",
          "",
          cid.clone(),
        ),
        this.#state.maxFrameBytes,
      );
    } catch (_e) {
      return false;
    }
    const replyCh = new Channel<MailboxReply>(1);
    const keptCh = replyCh.clone();
    this.#state.pending.update((list) => {
      list.push({ id: cid.clone(), ch: keptCh.clone() });
    });
    const sent = await safeSendBytes(
      this.#state.outbound,
      this.#state.closed,
      bytes,
    );
    if (!sent) {
      this.#state.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      return false;
    }
    const r = await Promise.race([
      recvReply(replyCh),
      actorExpire(effectiveTimeout),
    ]);
    if (r instanceof ActorExpired) {
      this.#state.pending.update((list) => {
        for (let i = (list.length as i64) - 1; i >= 0; i--) {
          if (list[i as usize].id === cid) list.splice(i, 1);
        }
      });
      return false;
    }
    return r.reply !== null && r.reply!.ok;
  }

  async monitor(actorName: string): Promise<MonitorHandle> throws ActorError {
    const r = this.ref<string, string>(actorName);
    return await r.monitor();
  }

  #removeFromRegistry(): void {
    const targetId = this.#state.peerId;
    this.#registry.list.update((list) => {
      for (let i = (list.length as i64) - 1; i >= 0; i--) {
        if (list[i as usize].peerId === targetId) list.splice(i, 1);
      }
    });
  }

  async close(): Promise<void> {
    failPeerState(this.#state, "disconnected", "peer closed");
    this.#removeFromRegistry();
    while (this.#state.activeTasks.load() > 0) await sleep(5);
  }

  [Symbol.dispose](): void {
    failPeerState(this.#state, "disconnected", "peer disposed");
    this.#removeFromRegistry();
  }
}

export class SupervisorHandle {
  #shared: SupervisorShared;
  #stopCh: Channel<boolean>;
  #done: Channel<boolean>;

  constructor(
    supShared: SupervisorShared,
    stopCh: Channel<boolean>,
    done: Channel<boolean>,
  ) {
    this.#shared = supShared;
    this.#stopCh = stopCh;
    this.#done = done;
  }

  restarts(): i64 {
    return this.#shared.restarts.load();
  }

  async stop(): Promise<void> {
    if (!this.#shared.stopped.exchange(true)) {
      this.#stopCh.close();
    }
    await this.#done.receive();
  }

  [Symbol.dispose](): void {
    if (!this.#shared.stopped.exchange(true)) {
      this.#stopCh.close();
    }
  }
}

type ServerConnEntry = {
  id: i64;
  stream: TcpStream;
  outbound: Channel<u8[]>;
};

type ConnMonitorEntry = {
  id: string;
  correlationId: string;
  actor: shared<LocalActorState>;
};

type StopHookEntry = {
  id: i64;
  ch: Channel<boolean>;
};

type NodeState = {
  nodeId: string;
  hostname: string;
  port: i64;
  authToken: string;
  maxFrameBytes: i64;
  handshakeTimeoutMs: i64;
  heartbeatIntervalMs: i64;
  heartbeatTimeoutMs: i64;
  defaultAskTimeoutMs: i64;
  closed: SharedFlag;
  stopper: AbortController;
  tasks: TaskCounter;
  nextConnId: Atomic<i64>;
  nextPeerId: Atomic<i64>;
  nextMonitorId: Atomic<i64>;
  nextHookId: Atomic<i64>;
  actors: Lock<Map<string, shared<LocalActorState>>>;
  serverConns: Lock<ServerConnEntry[]>;
  peers: PeerRegistry;
  stopHooks: Lock<StopHookEntry[]>;
};

async function serverConnWriterLoop(
  stream: TcpStream,
  outbound: Channel<u8[]>,
  tasks: TaskCounter,
): Promise<void> {
  try {
    while (true) {
      const bytes = await outbound.receive();
      if (bytes === null) break;
      try {
        await stream.write(bytes);
      } catch (_e) {
        stream.shutdown("both");
        break;
      }
    }
  } finally {
    tasks.n.sub(1);
  }
}

async function serverMonitorForwardLoop(
  monCh: Channel<DownEvent>,
  outbound: Channel<u8[]>,
  nodeId: string,
  monId: string,
  correlationId: string,
  maxFrameBytes: i64,
  connMonitors: shared<{ list: Lock<ConnMonitorEntry[]> }>,
  tasks: TaskCounter,
): Promise<void> {
  try {
    while (true) {
      const ev = await monCh.receive();
      if (ev === null) break;
      if (outbound.isClosed) break;
      try {
        const bytes = encodeFrame(
          makeFrame(
            "down",
            nodeId.clone(),
            "",
            ev.actor.clone(),
            correlationId.clone(),
            "",
            ev.error.clone(),
            ev.reason,
          ),
          maxFrameBytes,
        );
        const sent = await safeSendBytesCh(outbound, bytes);
        if (!sent) break;
      } catch (_e) {
        break;
      }
    }
  } finally {
    connMonitors.list.update((list) => {
      for (let i = (list.length as i64) - 1; i >= 0; i--) {
        if (list[i as usize].id === monId) list.splice(i, 1);
      }
    });
    tasks.n.sub(1);
  }
}

async function serverHandleAsk(
  actor: shared<LocalActorState>,
  payload: string,
  correlationId: string,
  nodeId: string,
  outbound: Channel<u8[]>,
  maxFrameBytes: i64,
  timeoutMs: i64,
  tasks: TaskCounter,
): Promise<void> {
  try {
    const replyCh = new Channel<MailboxReply>(1);
    const enqueued = await safeSendEnvelope(
      actor.inbox,
      actor.stopped,
      payload,
      replyCh.clone(),
    );
    if (!enqueued) {
      try {
        const bytes = encodeFrame(
          makeFrame(
            "reply_error",
            nodeId.clone(),
            "",
            actor.name.clone(),
            correlationId,
            "",
            "actor mailbox closed",
            "ACTOR_STOPPED",
          ),
          maxFrameBytes,
        );
        outbound.trySend(bytes);
      } catch (_e) {}
      return;
    }
    const r = await Promise.race([
      recvReply(replyCh),
      actorExpire(timeoutMs),
    ]);
    if (r instanceof ActorExpired) {
      try {
        const bytes = encodeFrame(
          makeFrame(
            "reply_error",
            nodeId.clone(),
            "",
            actor.name.clone(),
            correlationId,
            "",
            "actor ask timed out",
            "TIMEOUT",
          ),
          maxFrameBytes,
        );
        outbound.trySend(bytes);
      } catch (_e) {}
      return;
    }
    if (r.reply === null) {
      try {
        const bytes = encodeFrame(
          makeFrame(
            "reply_error",
            nodeId.clone(),
            "",
            actor.name.clone(),
            correlationId,
            "",
            "actor stopped before replying",
            "ACTOR_STOPPED",
          ),
          maxFrameBytes,
        );
        outbound.trySend(bytes);
      } catch (_e) {}
      return;
    }
    const rep = r.reply!;
    const frame = rep.ok
      ? makeFrame(
          "reply",
          nodeId.clone(),
          "",
          actor.name.clone(),
          correlationId,
          rep.payload,
        )
      : makeFrame(
          "reply_error",
          nodeId.clone(),
          "",
          actor.name.clone(),
          correlationId,
          "",
          rep.error,
          rep.errorCode,
        );
    try {
      const bytes = encodeFrame(frame, maxFrameBytes);
      outbound.trySend(bytes);
    } catch (_e) {}
  } finally {
    tasks.n.sub(1);
  }
}

async function handleServerConnection(
  state: shared<NodeState>,
  stream: TcpStream,
  connId: i64,
): Promise<void> {
  const outbound = new Channel<u8[]>(256);
  const keptStream = stream.clone();
  const keptOut = outbound.clone();
  state.serverConns.update((list) => {
    list.push({
      id: connId,
      stream: keptStream.clone(),
      outbound: keptOut.clone(),
    });
  });
  const connMonitors = shared({ list: new Lock<ConnMonitorEntry[]>([]) });
  let buf: FrameReadBuf = { bytes: [], at: 0 };
  try {
    // 1. Auth handshake bounded by handshakeTimeoutMs to prevent slowloris DoS.
    trySetSocketTimeouts(stream, state.handshakeTimeoutMs);
    let hello: WireFrame | null = null;
    try {
      hello = await readFrame(stream, buf, state.maxFrameBytes);
    } catch (_e) {
      return;
    }
    if (hello === null || hello!.kind !== "hello") {
      try {
        const errBytes = encodeFrame(
          makeFrame(
            "auth_error",
            state.nodeId.clone(),
            "",
            "",
            "",
            "",
            "expected hello frame",
            "PROTOCOL_ERROR",
          ),
          state.maxFrameBytes,
        );
        await stream.write(errBytes);
      } catch (_e) {}
      return;
    }
    if (
      state.authToken.length > 0 &&
      !constantTimeTokenEqual(state.authToken, hello!.token)
    ) {
      try {
        const errBytes = encodeFrame(
          makeFrame(
            "auth_error",
            state.nodeId.clone(),
            "",
            "",
            "",
            "",
            "invalid auth token",
            "AUTH_FAILED",
          ),
          state.maxFrameBytes,
        );
        await stream.write(errBytes);
      } catch (_e) {}
      return;
    }
    try {
      const welcome = encodeFrame(
        makeFrame("welcome", state.nodeId.clone()),
        state.maxFrameBytes,
      );
      await stream.write(welcome);
    } catch (_e) {
      return;
    }

    // Reset socket timeouts after authentication succeeds.
    trySetSocketTimeouts(stream, 0);

    // 2. Start writer task and process frames until EOF, framing error, or node close.
    state.tasks.n.add(1);
    spawn(
      serverConnWriterLoop(
        stream.clone(),
        outbound.clone(),
        state.tasks.clone(),
      ),
    );

    while (true) {
      if (state.closed.v.load()) break;
      let frame: WireFrame | null = null;
      try {
        frame = await readFrame(stream, buf, state.maxFrameBytes);
      } catch (_e) {
        break;
      }
      if (frame === null) break;
      const f = frame!;
      if (f.kind === "ping") {
        try {
          const pong = encodeFrame(
            makeFrame(
              "pong",
              state.nodeId.clone(),
              "",
              "",
              f.correlationId.clone(),
            ),
            state.maxFrameBytes,
          );
          outbound.trySend(pong);
        } catch (_e) {}
      } else if (f.kind === "lookup") {
        const exists = state.actors.update((map): boolean => {
          const found = map.get(f.actor);
          if (found === undefined) return false;
          const a = found;
          return !a.stopped.load();
        });
        try {
          const bytes = encodeFrame(
            makeFrame(
              "reply",
              state.nodeId.clone(),
              "",
              f.actor.clone(),
              f.correlationId.clone(),
              exists ? "true" : "false",
            ),
            state.maxFrameBytes,
          );
          outbound.trySend(bytes);
        } catch (_e) {}
      } else if (f.kind === "send") {
        const actor = state.actors.update(
          (map): shared<LocalActorState> | null => {
            const found = map.get(f.actor);
            if (found === undefined) return null;
            return found.clone();
          },
        );
        if (actor !== null) {
          const a = actor;
          await safeSendEnvelope(a.inbox, a.stopped, f.payload, null);
        }
      } else if (f.kind === "ask") {
        const actor = state.actors.update(
          (map): shared<LocalActorState> | null => {
            const found = map.get(f.actor);
            if (found === undefined) return null;
            return found.clone();
          },
        );
        let missing = actor === null;
        if (actor !== null) {
          const a = actor.clone();
          if (a.stopped.load()) missing = true;
        }
        if (missing) {
          try {
            const bytes = encodeFrame(
              makeFrame(
                "reply_error",
                state.nodeId.clone(),
                "",
                f.actor.clone(),
                f.correlationId.clone(),
                "",
                "actor not found: " + f.actor,
                "ACTOR_NOT_FOUND",
              ),
              state.maxFrameBytes,
            );
            outbound.trySend(bytes);
          } catch (_e) {}
        } else {
          state.tasks.n.add(1);
          spawn(
            serverHandleAsk(
              actor!.clone(),
              f.payload,
              f.correlationId,
              state.nodeId.clone(),
              outbound.clone(),
              state.maxFrameBytes,
              state.defaultAskTimeoutMs,
              state.tasks.clone(),
            ),
          );
        }
      } else if (f.kind === "monitor") {
        const actor = state.actors.update(
          (map): shared<LocalActorState> | null => {
            const found = map.get(f.actor);
            if (found === undefined) return null;
            return found.clone();
          },
        );
        let missing = actor === null;
        if (actor !== null) {
          const a = actor.clone();
          if (a.stopped.load()) missing = true;
        }
        if (missing) {
          try {
            const bytes = encodeFrame(
              makeFrame(
                "down",
                state.nodeId.clone(),
                "",
                f.actor.clone(),
                f.correlationId.clone(),
                "",
                "actor not found: " + f.actor,
                "not_found",
              ),
              state.maxFrameBytes,
            );
            outbound.trySend(bytes);
          } catch (_e) {}
        } else {
          const monId = "smon-" + String(state.nextMonitorId.add(1));
          const a = actor!.clone();
          const monCh = addLocalMonitor(a, monId.clone(), null);
          const cid = f.correlationId.clone();
          connMonitors.list.update((list) => {
            list.push({
              id: monId.clone(),
              correlationId: cid.clone(),
              actor: a.clone(),
            });
          });
          state.tasks.n.add(1);
          spawn(
            serverMonitorForwardLoop(
              monCh,
              outbound.clone(),
              state.nodeId.clone(),
              monId,
              cid,
              state.maxFrameBytes,
              connMonitors.clone(),
              state.tasks.clone(),
            ),
          );
        }
      } else if (f.kind === "unmonitor") {
        const removed = connMonitors.list.update((list) => {
          let out: ConnMonitorEntry[] = [];
          for (let i = (list.length as i64) - 1; i >= 0; i--) {
            if (list[i as usize].correlationId === f.correlationId) {
              out.push({
                id: list[i as usize].id.clone(),
                correlationId: list[i as usize].correlationId.clone(),
                actor: list[i as usize].actor.clone(),
              });
              list.splice(i, 1);
            }
          }
          return out;
        });
        for (let i: usize = 0; i < removed.length; i++) {
          removeLocalMonitor(removed[i].actor, removed[i].id);
        }
      }
    }
  } finally {
    const leftover = connMonitors.list.update((list) => {
      let out: ConnMonitorEntry[] = [];
      while (list.length > 0) {
        const item = list.pop();
        if (item !== undefined) out.push(item);
      }
      return out;
    });
    for (let i: usize = 0; i < leftover.length; i++) {
      removeLocalMonitor(leftover[i].actor, leftover[i].id);
    }
    outbound.close();
    stream.shutdown("both");
    state.serverConns.update((list) => {
      for (let i = (list.length as i64) - 1; i >= 0; i--) {
        if (list[i as usize].id === connId) list.splice(i, 1);
      }
    });
    state.tasks.n.sub(1);
  }
}

async function nodeAcceptLoop(
  state: shared<NodeState>,
  listener: TcpListener,
): Promise<void> {
  const stop = state.stopper.signal;
  try {
    while (true) {
      if (state.closed.v.load()) break;
      try {
        const conn = await listener.accept(stop.clone());
        if (state.closed.v.load()) {
          conn.shutdown("both");
          break;
        }
        const id = state.nextConnId.add(1);
        state.tasks.n.add(1);
        spawn(handleServerConnection(state.clone(), conn, id));
      } catch (e) {
        if (e instanceof AbortError || state.closed.v.load()) break;
        await sleep(20);
      }
    }
  } finally {
    state.tasks.n.sub(1);
  }
}

async function waitStopSignal(
  stopCh: Channel<boolean>,
): Promise<ActorExpired> {
  await stopCh.receive();
  return new ActorExpired();
}

async function linkWatchLoop(
  localActor: shared<LocalActorState>,
  monCh: Channel<DownEvent>,
  stopCh: Channel<boolean>,
  onTargetDown: ((ev: DownEvent) => void) | null,
  tasks: TaskCounter,
): Promise<void> {
  try {
    const r = await Promise.race([
      recvDown(monCh),
      waitStopSignal(stopCh),
    ]);
    if (r instanceof ActorExpired) return;
    if (r.event === null) return;
    const ev = r.event!;
    if (onTargetDown !== null) {
      onTargetDown({
        actor: ev.actor.clone(),
        nodeId: ev.nodeId.clone(),
        reason: ev.reason,
        error: ev.error.clone(),
      });
    }
    if (!localActor.stopped.exchange(true)) {
      localActor.inbox.close();
      const msg =
        "linked actor " + ev.actor + " went down (" + ev.reason + ")";
      failInFlight(localActor, "ACTOR_STOPPED", msg.clone());
      drainInbox(localActor, "ACTOR_STOPPED", msg);
      notifyLocalMonitors(
        localActor,
        "stopped",
        "linked actor " + ev.actor + " went down",
        true,
      );
    }
  } finally {
    tasks.n.sub(1);
  }
}

async function remoteSupervisorLoop(
  mon: MonitorHandle,
  supShared: SupervisorShared,
  nodeClosed: SharedFlag,
  stopCh: Channel<boolean>,
  done: Channel<boolean>,
  maxRestarts: i64,
  windowMs: i64,
  backoffMs: i64,
  restartOn: RestartOn,
  onRestart: (ev: DownEvent, attempt: i64) => Promise<void>,
  tasks: TaskCounter,
): Promise<void> {
  let times: i64[] = [];
  const monCh = mon.channel();
  try {
    while (true) {
      if (supShared.stopped.load() || nodeClosed.v.load()) break;
      const r = await Promise.race([
        recvDown(monCh.clone()),
        waitStopSignal(stopCh.clone()),
      ]);
      if (
        r instanceof ActorExpired ||
        supShared.stopped.load() ||
        nodeClosed.v.load()
      )
        break;
      if (r.event === null) break;
      const ev = r.event!;
      if (ev.reason === "node_closed") break;
      const shouldRestart =
        restartOn === "always" ||
        (restartOn === "crash" &&
          (ev.reason === "crashed" ||
            ev.reason === "disconnected" ||
            ev.reason === "not_found"));
      if (!shouldRestart) break;
      const now = Date.now();
      let recent: i64[] = [];
      for (let i: usize = 0; i < times.length; i++) {
        if (now - times[i] <= windowMs) recent.push(times[i]);
      }
      times = recent;
      if ((times.length as i64) >= maxRestarts) break;
      times.push(now);
      const attempt = supShared.restarts.add(1) + 1;
      if (backoffMs > 0) await sleep(backoffMs);
      if (supShared.stopped.load() || nodeClosed.v.load()) break;
      await onRestart(ev, attempt);
    }
  } finally {
    await mon.cancel();
    done.close();
    tasks.n.sub(1);
  }
}

function makeSingleRawFactory<Msg, Reply>(
  actorName: string,
  handler: (msg: Msg) => Promise<Reply> throws Error,
): () => RawActorHandler {
  const box = shared({
    name: actorName,
    handler,
  });
  return (): RawActorHandler => {
    const b = box.clone();
    return async (rawPayload: string): Promise<string> throws ActorError => {
      let parsed: Msg;
      try {
        parsed = JSON.parse<Msg>(rawPayload);
      } catch (e) {
        throw new ActorError(
          "PROTOCOL_ERROR",
          "failed to decode message for actor " + b.name + ": " + e.message,
        );
      }
      let res: Reply;
      const fn = b.handler.clone();
      try {
        res = await fn(parsed);
      } catch (e) {
        throw new ActorError("HANDLER_ERROR", e.message);
      }
      return JSON.stringify(res);
    };
  };
}

function makeSupervisedRawFactory<Msg, Reply>(
  actorName: string,
  factory: () => (msg: Msg) => Promise<Reply> throws Error,
): () => RawActorHandler {
  const box = shared({
    name: actorName,
    factory,
  });
  return (): RawActorHandler => {
    const b = box.clone();
    const fac = b.factory.clone();
    const typedHandler = fac();
    const hbox = shared({ name: b.name.clone(), handler: typedHandler });
    return async (rawPayload: string): Promise<string> throws ActorError => {
      let parsed: Msg;
      try {
        parsed = JSON.parse<Msg>(rawPayload);
      } catch (e) {
        throw new ActorError(
          "PROTOCOL_ERROR",
          "failed to decode message for actor " + hbox.name + ": " + e.message,
        );
      }
      let res: Reply;
      const fn = hbox.handler.clone();
      try {
        res = await fn(parsed);
      } catch (e) {
        throw new ActorError("HANDLER_ERROR", e.message);
      }
      return JSON.stringify(res);
    };
  };
}

export class ActorNode {
  readonly nodeId: string;
  readonly hostname: string;
  readonly port: i64;
  #state: shared<NodeState>;

  constructor(state: shared<NodeState>) {
    this.nodeId = state.nodeId.clone();
    this.hostname = state.hostname.clone();
    this.port = state.port;
    this.#state = state;
  }

  static create(options?: ActorNodeOptions): ActorNode {
    const nodeId =
      options !== undefined && options!.nodeId !== undefined
        ? options!.nodeId!
        : "node-" + String(Date.now());
    const hostname =
      options !== undefined && options!.hostname !== undefined
        ? options!.hostname!
        : "127.0.0.1";
    const authToken =
      options !== undefined && options!.authToken !== undefined
        ? options!.authToken!
        : "";
    const maxFrameBytes =
      options !== undefined && options!.maxFrameBytes !== undefined
        ? options!.maxFrameBytes!
        : DEFAULT_MAX_FRAME_BYTES;
    const handshakeTimeoutMs =
      options !== undefined && options!.handshakeTimeoutMs !== undefined
        ? options!.handshakeTimeoutMs!
        : DEFAULT_HANDSHAKE_TIMEOUT_MS;
    const heartbeatIntervalMs =
      options !== undefined && options!.heartbeatIntervalMs !== undefined
        ? options!.heartbeatIntervalMs!
        : DEFAULT_HEARTBEAT_INTERVAL_MS;
    const heartbeatTimeoutMs =
      options !== undefined && options!.heartbeatTimeoutMs !== undefined
        ? options!.heartbeatTimeoutMs!
        : DEFAULT_HEARTBEAT_TIMEOUT_MS;
    const defaultAskTimeoutMs =
      options !== undefined && options!.defaultAskTimeoutMs !== undefined
        ? options!.defaultAskTimeoutMs!
        : DEFAULT_ASK_TIMEOUT_MS;

    const state = shared<NodeState>({
      nodeId,
      hostname,
      port: 0,
      authToken,
      maxFrameBytes,
      handshakeTimeoutMs,
      heartbeatIntervalMs,
      heartbeatTimeoutMs,
      defaultAskTimeoutMs,
      closed: shared({ v: new Atomic<boolean>(false) }),
      stopper: new AbortController(),
      tasks: shared({ n: new Atomic<i64>(0) }),
      nextConnId: new Atomic<i64>(0),
      nextPeerId: new Atomic<i64>(0),
      nextMonitorId: new Atomic<i64>(0),
      nextHookId: new Atomic<i64>(0),
      actors: new Lock<Map<string, shared<LocalActorState>>>(new Map()),
      serverConns: new Lock<ServerConnEntry[]>([]),
      peers: shared({ list: new Lock<shared<PeerState>[]>([]) }),
      stopHooks: new Lock<StopHookEntry[]>([]),
    });
    return new ActorNode(state);
  }

  static async listen(
    options?: ActorNodeOptions,
  ): Promise<ActorNode> throws ActorError {
    const nodeId =
      options !== undefined && options!.nodeId !== undefined
        ? options!.nodeId!
        : "node-" + String(Date.now());
    const hostname =
      options !== undefined && options!.hostname !== undefined
        ? options!.hostname!
        : "127.0.0.1";
    const targetPort =
      options !== undefined && options!.port !== undefined
        ? options!.port!
        : 0;
    const authToken =
      options !== undefined && options!.authToken !== undefined
        ? options!.authToken!
        : "";
    const maxFrameBytes =
      options !== undefined && options!.maxFrameBytes !== undefined
        ? options!.maxFrameBytes!
        : DEFAULT_MAX_FRAME_BYTES;
    if (maxFrameBytes <= 0)
      throw new ActorError(
        "INVALID_ARGUMENT",
        "maxFrameBytes must be positive",
      );
    const handshakeTimeoutMs =
      options !== undefined && options!.handshakeTimeoutMs !== undefined
        ? options!.handshakeTimeoutMs!
        : DEFAULT_HANDSHAKE_TIMEOUT_MS;
    if (handshakeTimeoutMs <= 0)
      throw new ActorError(
        "INVALID_ARGUMENT",
        "handshakeTimeoutMs must be positive",
      );
    const heartbeatIntervalMs =
      options !== undefined && options!.heartbeatIntervalMs !== undefined
        ? options!.heartbeatIntervalMs!
        : DEFAULT_HEARTBEAT_INTERVAL_MS;
    const heartbeatTimeoutMs =
      options !== undefined && options!.heartbeatTimeoutMs !== undefined
        ? options!.heartbeatTimeoutMs!
        : DEFAULT_HEARTBEAT_TIMEOUT_MS;
    const defaultAskTimeoutMs =
      options !== undefined && options!.defaultAskTimeoutMs !== undefined
        ? options!.defaultAskTimeoutMs!
        : DEFAULT_ASK_TIMEOUT_MS;

    let listener: TcpListener;
    try {
      listener = await TcpListener.bind(hostname, targetPort);
    } catch (e) {
      throw new ActorError(
        "DISCONNECTED",
        "failed to bind ActorNode on " +
          hostname +
          ":" +
          String(targetPort) +
          ": " +
          e.message,
      );
    }
    const boundPort = listener.port;
    const state = shared<NodeState>({
      nodeId,
      hostname,
      port: boundPort,
      authToken,
      maxFrameBytes,
      handshakeTimeoutMs,
      heartbeatIntervalMs,
      heartbeatTimeoutMs,
      defaultAskTimeoutMs,
      closed: shared({ v: new Atomic<boolean>(false) }),
      stopper: new AbortController(),
      tasks: shared({ n: new Atomic<i64>(1) }),
      nextConnId: new Atomic<i64>(0),
      nextPeerId: new Atomic<i64>(0),
      nextMonitorId: new Atomic<i64>(0),
      nextHookId: new Atomic<i64>(0),
      actors: new Lock<Map<string, shared<LocalActorState>>>(new Map()),
      serverConns: new Lock<ServerConnEntry[]>([]),
      peers: shared({ list: new Lock<shared<PeerState>[]>([]) }),
      stopHooks: new Lock<StopHookEntry[]>([]),
    });
    spawn(nodeAcceptLoop(state.clone(), listener));
    return new ActorNode(state);
  }

  async spawn<Msg, Reply = string>(
    name: string,
    handler: (msg: Msg) => Promise<Reply> throws Error,
    options?: SpawnOptions,
  ): Promise<ActorRef<Msg, Reply>> throws ActorError {
    const rawFactory = makeSingleRawFactory<Msg, Reply>(name.clone(), handler);
    let policy: RestartPolicy = {
      restartOn: "never",
      maxRestarts: 0,
      windowMs: 10000,
      backoffMs: 0,
    };
    let onDown: ((ev: DownEvent) => void) | undefined = undefined;
    let capacity = DEFAULT_MAILBOX_CAPACITY;
    if (options !== undefined) {
      if (options!.restartPolicy !== undefined)
        policy = options!.restartPolicy!;
      if (options!.onDown !== undefined) onDown = options!.onDown!;
      if (options!.mailboxCapacity !== undefined)
        capacity = options!.mailboxCapacity!;
    }
    return await this.#spawnRaw<Msg, Reply>(
      name,
      rawFactory,
      policy,
      onDown,
      capacity,
    );
  }

  async register<Msg, Reply = string>(
    name: string,
    handler: (msg: Msg) => Promise<Reply> throws Error,
    options?: SpawnOptions,
  ): Promise<ActorRef<Msg, Reply>> throws ActorError {
    return await this.spawn<Msg, Reply>(name, handler, options);
  }

  async spawnSupervised<Msg, Reply = string>(
    name: string,
    factory: () => (msg: Msg) => Promise<Reply> throws Error,
    policy?: RestartPolicy,
    onDown?: (ev: DownEvent) => void,
    mailboxCapacity: i64 = DEFAULT_MAILBOX_CAPACITY,
  ): Promise<ActorRef<Msg, Reply>> throws ActorError {
    const rawFactory = makeSupervisedRawFactory<Msg, Reply>(
      name.clone(),
      factory,
    );
    return await this.#spawnRaw<Msg, Reply>(
      name,
      rawFactory,
      policy,
      onDown,
      mailboxCapacity,
    );
  }

  async #spawnRaw<Msg, Reply = string>(
    name: string,
    rawFactory: () => RawActorHandler,
    policy?: RestartPolicy,
    onDown?: (ev: DownEvent) => void,
    mailboxCapacity: i64 = DEFAULT_MAILBOX_CAPACITY,
  ): Promise<ActorRef<Msg, Reply>> throws ActorError {
    if (this.#state.closed.v.load())
      throw new ActorError("NODE_CLOSED", "actor node is closed");
    if (name.length === 0)
      throw new ActorError("INVALID_ARGUMENT", "actor name must not be empty");
    if (mailboxCapacity <= 0)
      throw new ActorError(
        "INVALID_ARGUMENT",
        "mailboxCapacity must be positive",
      );

    const maxRestarts =
      policy !== undefined && policy!.maxRestarts !== undefined
        ? policy!.maxRestarts!
        : 3;
    const windowMs =
      policy !== undefined && policy!.windowMs !== undefined
        ? policy!.windowMs!
        : 10000;
    const backoffMs =
      policy !== undefined && policy!.backoffMs !== undefined
        ? policy!.backoffMs!
        : 50;
    const restartOn: RestartOn =
      policy !== undefined && policy!.restartOn !== undefined
        ? policy!.restartOn!
        : "crash";

    validateRestartPolicy(maxRestarts, windowMs, backoffMs);

    const actor = shared<LocalActorState>({
      name: name.clone(),
      nodeId: this.nodeId.clone(),
      inbox: new Channel<MailboxEnvelope>(mailboxCapacity),
      stopped: new Atomic<boolean>(false),
      crashed: new Atomic<boolean>(false),
      crashMessage: new Lock<string[]>([]),
      inFlight: new Lock<Channel<MailboxReply>[]>([]),
      monitors: new Lock<MonitorEntry[]>([]),
      restarts: new Atomic<i64>(0),
    });

    if (onDown !== undefined) {
      const id = "cb-" + String(this.#state.nextMonitorId.add(1));
      addLocalMonitor(actor, id, onDown!);
    }

    const inserted = this.#state.actors.update((map): boolean => {
      const existing = map.get(name);
      if (existing !== undefined) {
        const cur = existing;
        if (!cur.stopped.load()) return false;
      }
      map.set(name.clone(), actor.clone());
      return true;
    });
    if (!inserted)
      throw new ActorError(
        "INVALID_ARGUMENT",
        "actor already registered: " + name,
      );

    this.#state.tasks.n.add(1);
    spawn(
      actorSupervisorLoop(
        actor.clone(),
        rawFactory,
        maxRestarts,
        windowMs,
        backoffMs,
        restartOn,
        this.#state.tasks.clone(),
      ),
    );

    return new ActorRef<Msg, Reply>(
      name,
      this.nodeId.clone(),
      true,
      actor,
      null,
      this.#state.defaultAskTimeoutMs,
    );
  }

  lookupLocal<Msg, Reply = string>(name: string): ActorRef<Msg, Reply> | null {
    const actor = this.#state.actors.update(
      (map): shared<LocalActorState> | null => {
        const found = map.get(name);
        if (found === undefined) return null;
        const a = found;
        if (a.stopped.load()) return null;
        return a.clone();
      },
    );
    if (actor === null) return null;
    return new ActorRef<Msg, Reply>(
      name,
      this.nodeId.clone(),
      true,
      actor,
      null,
      this.#state.defaultAskTimeoutMs,
    );
  }

  async lookup<Msg, Reply = string>(
    peer: Ref<PeerConnection>,
    name: string,
    timeoutMs: i64 = 0,
  ): Promise<ActorRef<Msg, Reply> | null> throws ActorError {
    return await peer.lookup<Msg, Reply>(name, timeoutMs);
  }

  actorNames(): string[] {
    return this.#state.actors.update((map) => {
      let names: string[] = [];
      for (const [k, v] of map.entries()) {
        if (!v.stopped.load()) names.push(k.clone());
      }
      return names;
    });
  }

  actorRestarts(name: string): i64 {
    return this.#state.actors.update((map): i64 => {
      const found = map.get(name);
      if (found === undefined) return 0;
      const a = found;
      return a.restarts.load();
    });
  }

  async stopActor(name: string): Promise<boolean> {
    const actor = this.#state.actors.update(
      (map): shared<LocalActorState> | null => {
        const found = map.get(name);
        if (found === undefined) return null;
        const copy = found.clone();
        map.delete(name);
        return copy;
      },
    );
    if (actor === null) return false;
    const a = actor;
    const wasStopped = a.stopped.exchange(true);
    a.inbox.close();
    if (!wasStopped) {
      failInFlight(a, "ACTOR_STOPPED", "actor stopped");
      drainInbox(a, "ACTOR_STOPPED", "actor stopped");
      notifyLocalMonitors(a, "stopped", "", true);
    }
    return true;
  }

  async connect(
    host: string,
    port: i64,
    options?: ConnectOptions,
  ): Promise<PeerConnection> throws ActorError {
    if (this.#state.closed.v.load())
      throw new ActorError("NODE_CLOSED", "actor node is closed");
    const token =
      options !== undefined && options!.authToken !== undefined
        ? options!.authToken!
        : this.#state.authToken.clone();
    const maxFrameBytes =
      options !== undefined && options!.maxFrameBytes !== undefined
        ? options!.maxFrameBytes!
        : this.#state.maxFrameBytes;
    const heartbeatIntervalMs =
      options !== undefined && options!.heartbeatIntervalMs !== undefined
        ? options!.heartbeatIntervalMs!
        : this.#state.heartbeatIntervalMs;
    const heartbeatTimeoutMs =
      options !== undefined && options!.heartbeatTimeoutMs !== undefined
        ? options!.heartbeatTimeoutMs!
        : this.#state.heartbeatTimeoutMs;
    const defaultAskTimeoutMs =
      options !== undefined && options!.defaultAskTimeoutMs !== undefined
        ? options!.defaultAskTimeoutMs!
        : this.#state.defaultAskTimeoutMs;
    const connectTimeoutMs =
      options !== undefined && options!.connectTimeoutMs !== undefined
        ? options!.connectTimeoutMs!
        : this.#state.handshakeTimeoutMs;
    if (connectTimeoutMs <= 0)
      throw new ActorError(
        "INVALID_ARGUMENT",
        "connectTimeoutMs must be positive",
      );

    const connRes = await Promise.race([
      connectTcpNoThrow(host.clone(), port),
      actorExpire(connectTimeoutMs),
    ]);
    if (connRes instanceof ActorExpired)
      throw new ActorError(
        "TIMEOUT",
        "connect to " +
          host +
          ":" +
          String(port) +
          " timed out after " +
          String(connectTimeoutMs) +
          "ms",
      );
    if (connRes.stream === null)
      throw new ActorError(
        "DISCONNECTED",
        "failed to connect to " +
          host +
          ":" +
          String(port) +
          ": " +
          connRes.error,
      );
    const stream = connRes.stream!;

    if (this.#state.closed.v.load()) {
      stream.shutdown("both");
      throw new ActorError("NODE_CLOSED", "actor node closed during connect");
    }

    // Bound handshake I/O with connectTimeoutMs.
    trySetSocketTimeouts(stream, connectTimeoutMs);

    let buf: FrameReadBuf = { bytes: [], at: 0 };
    try {
      const helloBytes = encodeFrame(
        makeFrame("hello", this.nodeId.clone(), token),
        maxFrameBytes,
      );
      await stream.write(helloBytes);
    } catch (e) {
      stream.shutdown("both");
      throw new ActorError(
        "DISCONNECTED",
        "handshake write failed: " + e.message,
      );
    }

    let reply: WireFrame | null = null;
    try {
      reply = await readFrame(stream, buf, maxFrameBytes);
    } catch (e) {
      stream.shutdown("both");
      throw e;
    }
    if (reply === null) {
      stream.shutdown("both");
      throw new ActorError(
        "DISCONNECTED",
        "remote node closed during handshake",
      );
    }
    if (reply!.kind === "auth_error") {
      stream.shutdown("both");
      throw new ActorError(
        parseErrorCode(
          reply!.reason.length > 0 ? reply!.reason : "AUTH_FAILED",
        ),
        reply!.error.length > 0 ? reply!.error : "authentication failed",
      );
    }
    if (reply!.kind !== "welcome") {
      stream.shutdown("both");
      throw new ActorError(
        "PROTOCOL_ERROR",
        "expected welcome frame, got " + reply!.kind,
      );
    }

    if (this.#state.closed.v.load()) {
      stream.shutdown("both");
      throw new ActorError("NODE_CLOSED", "actor node closed during handshake");
    }

    trySetSocketTimeouts(stream, 0);

    const peerId = this.#state.nextPeerId.add(1);
    const taskCount: i64 = heartbeatIntervalMs > 0 ? 3 : 2;
    const peerState = shared<PeerState>({
      peerId,
      localNodeId: this.nodeId.clone(),
      remoteNodeId: reply!.nodeId.clone(),
      host: host.clone(),
      port,
      maxFrameBytes,
      heartbeatIntervalMs,
      heartbeatTimeoutMs,
      defaultAskTimeoutMs,
      stream: stream.clone(),
      outbound: new Channel<u8[]>(256),
      closed: new Atomic<boolean>(false),
      nextId: new Atomic<i64>(0),
      activeTasks: new Atomic<i64>(taskCount),
      pending: new Lock<PendingEntry[]>([]),
      monitors: new Lock<RemoteMonitorEntry[]>([]),
      lastPongMs: new Atomic<i64>(Date.now()),
    });

    this.#state.peers.list.update((list) => {
      list.push(peerState.clone());
    });

    spawn(peerWriterLoop(peerState.clone()));
    spawn(peerReaderLoop(peerState.clone(), buf));
    if (heartbeatIntervalMs > 0) {
      spawn(peerHeartbeatLoop(peerState.clone()));
    }

    return new PeerConnection(peerState, this.#state.peers.clone());
  }

  async monitor<Msg, Reply = string>(
    ref: Ref<ActorRef<Msg, Reply>>,
  ): Promise<MonitorHandle> throws ActorError {
    return await ref.monitor();
  }

  async link<Msg, Reply = string>(
    localActorName: string,
    target: Ref<ActorRef<Msg, Reply>>,
    onTargetDown?: (ev: DownEvent) => void,
  ): Promise<MonitorHandle> throws ActorError {
    if (this.#state.closed.v.load())
      throw new ActorError("NODE_CLOSED", "actor node is closed");
    const local = this.#state.actors.update(
      (map): shared<LocalActorState> | null => {
        const found = map.get(localActorName);
        if (found === undefined) return null;
        const a = found;
        if (a.stopped.load()) return null;
        return a.clone();
      },
    );
    if (local === null)
      throw new ActorError(
        "ACTOR_NOT_FOUND",
        "local actor not found: " + localActorName,
      );
    // Single monitor subscription; attachStop cancels the link watcher on cancel() or node.close().
    const mon = await target.monitor();
    const stopCh = new Channel<boolean>(1);
    const hookId = this.#state.nextHookId.add(1);
    const keptStop = stopCh.clone();
    this.#state.stopHooks.update((list) => {
      list.push({ id: hookId, ch: keptStop.clone() });
    });
    mon.attachStop(stopCh.clone());
    const watchCh = mon.channel();
    this.#state.tasks.n.add(1);
    spawn(
      linkWatchLoop(
        local!,
        watchCh,
        stopCh,
        onTargetDown !== undefined ? onTargetDown! : null,
        this.#state.tasks.clone(),
      ),
    );
    return mon;
  }

  async superviseRemote(
    peer: Ref<PeerConnection>,
    actorName: string,
    policy: RestartPolicy,
    onRestart: (ev: DownEvent, attempt: i64) => Promise<void>,
  ): Promise<SupervisorHandle> throws ActorError {
    if (this.#state.closed.v.load())
      throw new ActorError("NODE_CLOSED", "actor node is closed");
    const maxRestarts =
      policy.maxRestarts !== undefined ? policy.maxRestarts! : 3;
    const windowMs = policy.windowMs !== undefined ? policy.windowMs! : 10000;
    const backoffMs = policy.backoffMs !== undefined ? policy.backoffMs! : 50;
    const restartOn: RestartOn =
      policy.restartOn !== undefined ? policy.restartOn! : "crash";
    validateRestartPolicy(maxRestarts, windowMs, backoffMs);

    const mon = await peer.monitor(actorName);
    const supShared: SupervisorShared = shared({
      stopped: new Atomic<boolean>(false),
      restarts: new Atomic<i64>(0),
    });
    const stopCh = new Channel<boolean>(1);
    const hookId = this.#state.nextHookId.add(1);
    const keptStop = stopCh.clone();
    this.#state.stopHooks.update((list) => {
      list.push({ id: hookId, ch: keptStop.clone() });
    });
    const done = new Channel<boolean>(1);
    this.#state.tasks.n.add(1);
    spawn(
      remoteSupervisorLoop(
        mon,
        supShared.clone(),
        this.#state.closed.clone(),
        stopCh.clone(),
        done.clone(),
        maxRestarts,
        windowMs,
        backoffMs,
        restartOn,
        onRestart,
        this.#state.tasks.clone(),
      ),
    );
    return new SupervisorHandle(supShared, stopCh, done);
  }

  #beginShutdown(): shared<PeerState>[] {
    if (!this.#state.closed.v.exchange(true)) {
      this.#state.stopper.abort();
    }
    const hooks = this.#state.stopHooks.update((list) => {
      let copy: StopHookEntry[] = [];
      while (list.length > 0) {
        const h = list.pop();
        if (h !== undefined) copy.push(h);
      }
      return copy;
    });
    for (let i: usize = 0; i < hooks.length; i++) {
      hooks[i].ch.close();
    }
    const peers = this.#state.peers.list.update((list) => {
      let copy: shared<PeerState>[] = [];
      while (list.length > 0) {
        const p = list.pop();
        if (p !== undefined) copy.push(p);
      }
      return copy;
    });
    for (let i: usize = 0; i < peers.length; i++) {
      failPeerState(peers[i], "node_closed", "node closing");
    }
    const conns = this.#state.serverConns.update((list) => {
      let copy: ServerConnEntry[] = [];
      for (let i: usize = 0; i < list.length; i++) {
        copy.push({
          id: list[i].id,
          stream: list[i].stream.clone(),
          outbound: list[i].outbound.clone(),
        });
      }
      return copy;
    });
    for (let i: usize = 0; i < conns.length; i++) {
      conns[i].outbound.close();
      conns[i].stream.shutdown("both");
    }
    const actors = this.#state.actors.update((map) => {
      let copy: shared<LocalActorState>[] = [];
      for (const [_k, v] of map.entries()) copy.push(v.clone());
      map.clear();
      return copy;
    });
    for (let i: usize = 0; i < actors.length; i++) {
      const a = actors[i].clone();
      const wasStopped = a.stopped.exchange(true);
      a.inbox.close();
      if (!wasStopped) {
        failInFlight(a, "NODE_CLOSED", "actor node closed");
        drainInbox(a, "NODE_CLOSED", "actor node closed");
        notifyLocalMonitors(a, "node_closed", "actor node closed", true);
      }
    }
    return peers;
  }

  async close(): Promise<void> {
    const peers = this.#beginShutdown();
    for (let i: usize = 0; i < peers.length; i++) {
      while (peers[i].activeTasks.load() > 0) await sleep(5);
    }
    while (this.#state.tasks.n.load() > 0) await sleep(5);
  }

  [Symbol.dispose](): void {
    this.#beginShutdown();
  }
}
