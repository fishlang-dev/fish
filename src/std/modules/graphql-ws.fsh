// GraphQL over WebSocket, as the graphql-ws package's protocol (graphql-transport-ws) has it: the
// client initialises the connection and is acknowledged, then subscribes to operations by id; a
// subscription sends a next message per event its root field's AsyncGenerator yields, and a
// query or mutation one, each ending with complete, or with error when it couldn't run. Either
// side completes an operation by id, and pings are answered with pongs.

const GQL_WS_PROTOCOL = "graphql-transport-ws";
// How long a client has to send connection_init, as graphql-ws waits by default.
const GQL_WS_INIT_WAIT: i64 = 3000;

// Where a subscription field's events go, @objectType's __gqlSubscribe handing each one over: run
// against the operation and sent to the client as a next message. A failure ends the operation
// with an error message.
export class GqlEvents {
  #state: shared<GqlState>;
  #root: shared<GqlHeld>;
  #rootType: string;
  #op: GqlOperation;
  #doc: GqlDocument;
  #vars: Map<string, Json>;
  #id: string;
  #sender: WebSocketSender;
  #stop: AbortSignal;
  // The root field's response key and where it is in the document, for a failure's error.
  #key: string;
  #start: i64;
  #failed: boolean = false;

  constructor(
    state: shared<GqlState>,
    root: shared<GqlHeld>,
    rootType: string,
    op: GqlOperation,
    doc: GqlDocument,
    vars: Map<string, Json>,
    id: string,
    sender: WebSocketSender,
    stop: AbortSignal,
    key: string,
    start: i64,
  ) {
    this.#state = state;
    this.#root = root;
    this.#rootType = rootType;
    this.#op = op;
    this.#doc = doc;
    this.#vars = vars;
    this.#id = id;
    this.#sender = sender;
    this.#stop = stop;
    this.#key = key;
    this.#start = start;
  }

  async emit(this: Mut<this>, event: GqlOut): Promise<void> {
    const body = await gqlLoading(
      this.#state.clone(),
      this.#root.clone(),
      this.#rootType.clone(),
      this.#op.clone(),
      this.#doc.clone(),
      this.#state.types.clone(),
      this.#vars.clone(),
      event,
    );
    // The client may have completed the operation while the event ran.
    if (this.#stop.aborted) return;
    gqlWsSend(this.#sender, this.#id.clone(), "next", body);
  }

  fail(this: Mut<this>, message: string) {
    this.#failed = true;
    if (this.#stop.aborted) return;
    let e = new Map<string, Json>();
    e.set("message", message);
    const at: Json[] = [gqlLocation(this.#doc.lines, this.#start)];
    e.set("locations", at);
    const path: Json[] = [this.#key.clone()];
    e.set("path", path);
    const errors: Json[] = [e];
    gqlWsSend(this.#sender, this.#id.clone(), "error", errors);
  }

  failed(this: Ref<this>): boolean {
    return this.#failed;
  }
}

// An operation running on a connection: its controller, and which of the connection's operations it
// is, so one ending removes itself and not a later one given the same id.
class GqlWsOp {
  n: i64;
  stop: AbortController;
  constructor(n: i64, stop: AbortController) {
    this.n = n;
    this.stop = stop;
  }
}

// What a connection's session shares with its operations' tasks.
class GqlWsLive {
  ops: Lock<Map<string, GqlWsOp>> = new Lock(new Map<string, GqlWsOp>());
  acked: Atomic<i64> = new Atomic(0);
}

// A message as graphql-ws writes one: id, type, then payload, the id and payload left out when
// null.
function gqlWsSend(
  sender: Ref<WebSocketSender>,
  id: string | null,
  type: string,
  payload: Json,
) {
  let m = new Map<string, Json>();
  if (id !== null) m.set("id", id);
  m.set("type", type);
  if (payload !== null) m.set("payload", payload);
  sender.send(JSON.stringify(m));
}

function gqlWsObject(v: Ref<Json>): boolean {
  return v instanceof Map || Array.isArray(v);
}

// Whether a member is missing, null or passes the check graphql-ws makes of it.
function gqlWsOptional(
  m: Ref<Map<string, Json>>,
  key: string,
  kind: string,
): boolean {
  const v = m.get(key);
  if (v === undefined || v === null) return true;
  if (kind === "string") return typeof v === "string";
  return gqlWsObject(v);
}

function gqlWsId(m: Ref<Map<string, Json>>): string | null {
  const v = m.get("id");
  if (typeof v === "string" && v.length > 0) return v.clone();
  return null;
}

// A message's type when it is one graphql-ws's protocol defines and is well formed, or "".
function gqlWsType(msg: Ref<Json>): string {
  if (!(msg instanceof Map)) return "";
  const t = msg.get("type");
  if (typeof t !== "string") return "";
  if (
    t === "connection_init" ||
    t === "connection_ack" ||
    t === "ping" ||
    t === "pong"
  )
    return gqlWsOptional(msg, "payload", "object") ? t.clone() : "";
  if (gqlWsId(msg) === null) return "";
  if (t === "complete") return t.clone();
  const payload = msg.get("payload");
  if (payload === undefined) return "";
  if (t === "next") return payload instanceof Map ? t.clone() : "";
  if (t === "error") return Array.isArray(payload) ? t.clone() : "";
  if (t !== "subscribe" || !(payload instanceof Map)) return "";
  const query = payload.get("query");
  if (typeof query !== "string") return "";
  if (
    !gqlWsOptional(payload, "variables", "object") ||
    !gqlWsOptional(payload, "operationName", "string") ||
    !gqlWsOptional(payload, "extensions", "object")
  )
    return "";
  return t.clone();
}

// Whether the client offered graphql-ws's protocol in the handshake.
function gqlWsOffered(offered: string): boolean {
  for (const part of offered.split(","))
    if (part.trim() === GQL_WS_PROTOCOL) return true;
  return false;
}

// Closes a connection whose client hasn't initialised it in time.
async function gqlWsInitTimeout(
  sender: WebSocketSender,
  live: shared<GqlWsLive>,
): Promise<void> {
  await sleep(GQL_WS_INIT_WAIT);
  if (live.acked.load() === 0)
    sender.close(4408, "Connection initialisation timeout");
}

// A connection's session: its messages read in order until it closes, every operation still
// running then stopped.
async function gqlWsSession(
  state: shared<GqlState>,
  ws: ServerWebSocket,
  req: Request,
): Promise<void> {
  const offered = req.headers.get("sec-websocket-protocol") ?? "";
  if (!gqlWsOffered(offered)) {
    ws.close(4406, "Subprotocol not acceptable");
    return;
  }
  const sender = ws.sender();
  const live = shared(new GqlWsLive());
  spawn(gqlWsInitTimeout(sender.clone(), live.clone()));
  let inited = false;
  let n: i64 = 0;
  for await (const text of ws) {
    let msg: Json = null;
    let type = "";
    if (typeof text === "string") {
      try {
        msg = JSON.parse(text);
        type = gqlWsType(msg);
      } catch (e) {
        type = "";
      }
    }
    if (type.length === 0) {
      ws.close(4400, "Invalid message received");
      break;
    }
    if (!(msg instanceof Map)) break;
    if (type === "connection_init") {
      if (inited) {
        ws.close(4429, "Too many initialisation requests");
        break;
      }
      inited = true;
      live.acked.store(1);
      gqlWsSend(sender, null, "connection_ack", null);
    } else if (type === "ping") {
      let payload: Json = null;
      const given = msg.get("payload");
      if (given !== undefined) payload = given.clone();
      gqlWsSend(sender, null, "pong", payload);
    } else if (type === "pong") {
      continue;
    } else if (type === "subscribe") {
      if (live.acked.load() === 0) {
        ws.close(4401, "Unauthorized");
        break;
      }
      const id = gqlWsId(msg) ?? "";
      const taken = live.ops.update((ops) => ops.has(id));
      if (taken) {
        const reason = "Subscriber for " + id + " already exists";
        ws.close(
          4409,
          new TextEncoder().encode(reason).length > 123
            ? "Subscriber already exists"
            : reason,
        );
        break;
      }
      n++;
      const stop = new AbortController();
      const op = new GqlWsOp(n, stop.clone());
      live.ops.update((ops) => {
        ops.set(id.clone(), op);
      });
      let payload: Json = null;
      const given = msg.get("payload");
      if (given !== undefined) payload = given.clone();
      spawn(
        gqlWsTask(
          state.clone(),
          id,
          payload,
          sender.clone(),
          stop.signal,
          live.clone(),
          n,
        ),
      );
    } else if (type === "complete") {
      const id = gqlWsId(msg) ?? "";
      live.ops.update((ops) => {
        const op = ops.get(id);
        if (op !== undefined) op.stop.abort();
        ops.delete(id);
      });
    } else {
      ws.close(4400, "Unexpected message of type " + type + " received");
      break;
    }
  }
  live.ops.update((ops) => {
    for (const op of ops.values()) op.stop.abort();
    ops.clear();
  });
}

// Ends an operation its resolver panicked in: lets its id go and tells the client, which would wait
// on it otherwise.
class GqlWsPanicked {
  private sender: WebSocketSender;
  private live: shared<GqlWsLive>;
  private id: string;
  private n: i64;
  ended: boolean = false;
  constructor(
    sender: WebSocketSender,
    live: shared<GqlWsLive>,
    id: string,
    n: i64,
  ) {
    this.sender = sender;
    this.live = live;
    this.id = id;
    this.n = n;
  }
  [Symbol.dispose](): void {
    if (this.ended) return;
    if (!gqlWsForget(this.live, this.id, this.n)) return;
    const errors: GqlError[] = [new GqlError("Internal server error", -1)];
    gqlWsErrors(this.sender, this.id.clone(), "", errors);
  }
}

// Lets operation n's id go, giving false when the client had already ended it.
function gqlWsForget(
  live: Ref<shared<GqlWsLive>>,
  id: Ref<string>,
  n: i64,
): boolean {
  return live.ops.update((ops): boolean => {
    const op = ops.get(id);
    return op !== undefined && op.n === n && ops.delete(id);
  });
}

// Runs one operation until it ends or is stopped, then lets its id go, before complete is sent so
// the client may reuse the id at once.
async function gqlWsTask(
  state: shared<GqlState>,
  id: string,
  payload: Json,
  sender: WebSocketSender,
  stop: AbortSignal,
  live: shared<GqlWsLive>,
  n: i64,
): Promise<void> {
  using panicked = new GqlWsPanicked(
    sender.clone(),
    live.clone(),
    id.clone(),
    n,
  );
  const ended = await Promise.race([
    gqlWsRun(state, id.clone(), payload, sender.clone(), stop.clone()),
    gqlWsStopped(stop.clone()),
  ]);
  panicked.ended = true;
  gqlWsForget(live, id, n);
  if (ended && !stop.aborted) gqlWsSend(sender, id, "complete", null);
}

async function gqlWsStopped(stop: AbortSignal): Promise<boolean> {
  while (!stop.aborted) {
    try {
      await sleep(86400000, stop.clone());
    } catch (e) {}
  }
  return false;
}

function gqlWsErrors(
  sender: Ref<WebSocketSender>,
  id: string,
  source: string,
  errors: Ref<GqlError[]>,
) {
  gqlWsSend(sender, id, "error", gqlErrorsJson(source, errors));
}

// Runs a subscribe message's operation: true once it ran and complete is owed, false when it
// ended with an error message.
async function gqlWsRun(
  state: shared<GqlState>,
  id: string,
  payload: Json,
  sender: WebSocketSender,
  stop: AbortSignal,
): Promise<boolean> {
  if (!(payload instanceof Map)) return false;
  let source = "";
  const q = payload.get("query");
  if (typeof q === "string") source = q.clone();
  let variables: Json = null;
  const v = payload.get("variables");
  if (v !== undefined) variables = v.clone();
  let operationName = "";
  const o = payload.get("operationName");
  if (typeof o === "string") operationName = o.clone();
  let doc = new GqlDocument();
  try {
    doc = parseGraphql(source);
  } catch (e) {
    const errors: GqlError[] = [e];
    gqlWsErrors(sender, id, source, errors);
    return false;
  }
  const problems = validateGraphql(
    doc,
    state.types,
    state.queryType,
    state.mutationType,
    state.subscriptionType,
  );
  if (problems.length > 0) {
    gqlWsErrors(sender, id, source, problems);
    return false;
  }
  let chosen: i64 = -1;
  for (let i: usize = 0; i < doc.operations.length; i++) {
    if (
      operationName.length === 0
        ? doc.operations.length === 1
        : doc.operations[i].name === operationName
    )
      chosen = i as i64;
  }
  if (chosen < 0) {
    const errors: GqlError[] = [
      new GqlError("Unable to identify operation", -1),
    ];
    gqlWsErrors(sender, id, source, errors);
    return false;
  }
  const op = doc.operations[chosen as usize].clone();
  let wrong: GqlError[] = [];
  const vars = gqlCoerceVariables(op, variables, wrong, state.types);
  if (wrong.length > 0) {
    gqlWsSend(
      sender,
      id,
      "next",
      gqlResponse(gqlErrorsJson(source, wrong), null, false),
    );
    return true;
  }
  const limitRootType =
    op.kind === "mutation"
      ? state.mutationType.clone()
      : op.kind === "subscription"
        ? state.subscriptionType.clone()
        : state.queryType.clone();
  const limitProblems = checkGraphqlLimits(
    doc,
    op,
    limitRootType,
    state.types,
    vars,
    state.maxDepth,
    state.maxComplexity,
    state.defaultListSize,
    state.fieldCosts,
  );
  if (limitProblems.length > 0) {
    gqlWsErrors(sender, id, source, limitProblems);
    return false;
  }
  if (op.kind !== "subscription") {
    const mutating = op.kind === "mutation";
    const root = mutating ? state.mutation[0].clone() : state.query.clone();
    const rootType = mutating
      ? state.mutationType.clone()
      : state.queryType.clone();
    const body = await gqlLoading(
      state.clone(),
      root,
      rootType,
      op,
      doc,
      state.types.clone(),
      vars,
      null,
    );
    if (!stop.aborted) gqlWsSend(sender, id, "next", body);
    return true;
  }
  const root = state.subscription[0].clone();
  const rootType = state.subscriptionType.clone();
  const run = new GqlRun(
    state.clone(),
    doc.clone(),
    state.types.clone(),
    vars.clone(),
  );
  const fields = run.collect(rootType, [op.set]);
  if (fields.length === 0) return true;
  const sel =
    doc.sets[fields[0].refs[0] as usize][fields[0].refs[1] as usize].clone();
  const def = state.types.field(rootType, sel.name);
  if (def === null) return true;
  let events = new GqlEvents(
    state.clone(),
    root.clone(),
    rootType.clone(),
    op,
    doc,
    vars.clone(),
    id,
    sender,
    stop,
    sel.key.clone(),
    sel.start,
  );
  let args = new Map<string, Json>();
  try {
    args = gqlCoerceArgs(sel, def, vars, state.types);
  } catch (e) {
    events.fail(e.message);
    return false;
  }
  const field = new GqlField(sel.name.clone(), args);
  await root.obj.__gqlSubscribe(field, events);
  return !events.failed();
}
