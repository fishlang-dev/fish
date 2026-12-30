// CRDT WebSocket sync server and client: concurrent @document editing, authorize enforcement,
// background reconnect and catch-up, onChange callback, status transitions, persistent random
// replica name, and custom DocStore persistence.
import {
  connectDocument,
  type DocDelta,
  type DocState,
  type DocStore,
  document,
  GCounter,
  LWWMap,
  MemoryDocStore,
  PNCounter,
  type SyncAccess,
  SyncClient,
  SyncServer,
  type SyncServerMessage,
  type SyncStatus,
  Text,
} from "../../src/std/modules/crdt.fsh";

@document class CollabDoc {
  body: Text;
  votes: PNCounter;
  views: GCounter;
  meta: LWWMap<string>;
}

async function startServer(
  handler: (req: Request) => Promise<Response>,
): Promise<HttpServer> {
  try {
    return await serve({ port: 0 }, handler);
  } catch (e) {
    assert(false, e.message);
    unreachable();
  }
}

async function waitUntil(
  cond: () => boolean,
  timeoutMs: i64 = 5000,
): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (cond()) return true;
    await sleep(15);
  }
  return cond();
}

test(
  "two clients edit a @document concurrently and converge over SyncServer with MemoryDocStore",
  async () => {
    const store = new MemoryDocStore();
    const sync = SyncServer.withStore<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
      store.clone(),
    );

    let app = new Router();
    sync.mount(app, "/docs/:docId");
    const server = await startServer(app.handler());
    const url = `ws://127.0.0.1:${server.port}/docs/room-1`;

    const aChanges = shared({ count: new Atomic<i64>(0) });
    const bChanges = shared({ count: new Atomic<i64>(0) });
    const aCh = aChanges.clone();
    const bCh = bChanges.clone();

    const clientA = await connectDocument<CollabDoc>(
      url.clone(),
      (r: string) => new CollabDoc(r),
      {
        onChange: (_delta: DocDelta) => {
          aCh.count.add(1);
        },
      },
    );
    const clientB = await connectDocument<CollabDoc>(
      url.clone(),
      (r: string) => new CollabDoc(r),
      {
        onChange: (_delta: DocDelta) => {
          bCh.count.add(1);
        },
      },
    );

    assert(clientA.replica.length > 0, "clientA must have a random replica id");
    assert(clientB.replica.length > 0, "clientB must have a random replica id");
    assert(
      clientA.replica !== clientB.replica,
      "distinct clients must generate distinct random replica ids",
    );
    assert(
      clientA.read((d) => d.replica) === clientA.replica,
      "document replica matches client replica",
    );

    assert(await clientA.waitForStatus("connected", 3000), "clientA connected");
    assert(await clientB.waitForStatus("connected", 3000), "clientB connected");

    // Concurrent edits on both clients.
    clientA.update((d) => {
      try {
        d.body.insert(0, "hello");
      } catch (e) {
        assert(false, e.message);
      }
      d.votes.increment(4);
      d.views.increment(2);
      d.meta.set("author", "alice");
    });
    clientB.update((d) => {
      try {
        d.body.insert(0, "world");
      } catch (e) {
        assert(false, e.message);
      }
      d.votes.decrement(1);
      d.views.increment(3);
      d.meta.set("lang", "fish");
    });

    assert(await clientA.waitForSync(3000), "clientA synced");
    assert(await clientB.waitForSync(3000), "clientB synced");

    const converged = await waitUntil(
      () =>
        clientA.read((d) => d.body.toString()) ===
          clientB.read((d) => d.body.toString()) &&
        clientA.read((d) => d.body.length) === 10 &&
        clientA.read((d) => d.votes.value) === 3 &&
        clientB.read((d) => d.votes.value) === 3 &&
        clientA.read((d) => d.views.value) === 5 &&
        clientB.read((d) => d.views.value) === 5 &&
        clientA.read((d) => d.meta.get("lang")) === "fish" &&
        clientB.read((d) => d.meta.get("author")) === "alice",
      3000,
    );
    assert(converged, "clients A and B must converge to identical document state");
    assert(aChanges.count.load() > 0, "clientA onChange fired for remote edits");
    assert(bChanges.count.load() > 0, "clientB onChange fired for remote edits");
    assert(store.has("room-1"), "MemoryDocStore persisted room-1");

    // A late-joining third client catches up from the server state.
    const clientC = await SyncClient.connect<CollabDoc>(
      url.clone(),
      (r: string) => new CollabDoc(r),
    );
    assert(await clientC.waitForStatus("connected", 3000), "clientC connected");
    const caughtUp = await waitUntil(
      () =>
        clientC.read((d) => d.body.toString()) ===
          clientA.read((d) => d.body.toString()) &&
        clientC.read((d) => d.votes.value) === 3 &&
        clientC.read((d) => d.views.value) === 5 &&
        clientC.read((d) => d.meta.get("author")) === "alice" &&
        clientC.read((d) => d.meta.get("lang")) === "fish",
      3000,
    );
    assert(caughtUp, "late-joining clientC caught up to converged state");

    clientA.close();
    clientB.close();
    clientC.close();
    await clientA.finished;
    await clientB.finished;
    await clientC.finished;
    assert(clientA.status === "closed", "clientA status closed");
    server.stop();
    await server.finished;
  },
  { timeout: 30_000, leaks: false },
);

test(
  "authorize enforces none (403), read (receives updates, writes rejected), and write",
  async () => {
    const sync = new SyncServer<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (req: Request, docId: string): Promise<SyncAccess> => {
        if (docId === "secret") return "none";
        const role = req.headers.get("x-role") ?? "none";
        if (role === "write") return "write";
        if (role === "read") return "read";
        return "none";
      },
    );

    let app = new Router();
    sync.mount(app, "/docs/:docId");
    const server = await startServer(app.handler());

    // 1. "none" rejects WebSocket upgrade with 403 Forbidden.
    const deniedErrors = shared({
      codes: new Lock<string[]>([]),
    });
    const dErr = deniedErrors.clone();
    let noneHeaders = new Headers();
    noneHeaders.set("x-role", "none");
    const deniedClient = await connectDocument<CollabDoc>(
      `ws://127.0.0.1:${server.port}/docs/doc-auth`,
      (r: string) => new CollabDoc(r),
      {
        headers: noneHeaders,
        onError: (code: string, _msg: string) => {
          dErr.codes.update((c) => {
            c.push(code);
          });
        },
      },
    );
    assert(
      await deniedClient.waitForStatus("closed", 3000),
      "unauthorized client transitions to closed on 403",
    );
    assert(
      deniedErrors.codes.update((c) => c.includes("forbidden")),
      "unauthorized client received forbidden error",
    );

    // Also verify raw HTTP 403 status on upgrade attempt for forbidden docId.
    let rawErr = "";
    const rawWs = new WebSocket(`ws://127.0.0.1:${server.port}/docs/secret`);
    try {
      await rawWs.opened();
    } catch (e) {
      rawErr = e.message;
    }
    assert(
      rawErr.includes("403"),
      `expected 403 on rejected upgrade, got: ${rawErr}`,
    );

    // 2. "write" peer and "read" peer on the same document.
    let writeHeaders = new Headers();
    writeHeaders.set("x-role", "write");
    const writer = await connectDocument<CollabDoc>(
      `ws://127.0.0.1:${server.port}/docs/doc-auth`,
      (r: string) => new CollabDoc(r),
      { headers: writeHeaders },
    );

    const readerErrors = shared({ codes: new Lock<string[]>([]) });
    const rErr = readerErrors.clone();
    const readerChanges = shared({ count: new Atomic<i64>(0) });
    const rCh = readerChanges.clone();
    let readHeaders = new Headers();
    readHeaders.set("x-role", "read");
    const reader = await connectDocument<CollabDoc>(
      `ws://127.0.0.1:${server.port}/docs/doc-auth`,
      (r: string) => new CollabDoc(r),
      {
        headers: readHeaders,
        onChange: (_delta: DocDelta) => {
          rCh.count.add(1);
        },
        onError: (code: string, _msg: string) => {
          rErr.codes.update((c) => {
            c.push(code);
          });
        },
      },
    );

    assert(await writer.waitForStatus("connected", 3000), "writer connected");
    assert(await reader.waitForStatus("connected", 3000), "reader connected");

    // Writer mutates -> reader receives update.
    writer.update((d) => {
      try {
        d.body.insert(0, "official");
      } catch (e) {
        assert(false, e.message);
      }
      d.votes.increment(7);
    });
    assert(await writer.waitForSync(3000), "writer synced");
    assert(
      await waitUntil(
        () =>
          reader.read((d) => d.body.toString()) === "official" &&
          reader.read((d) => d.votes.value) === 7,
        3000,
      ),
      "reader received writer's updates",
    );
    assert(readerChanges.count.load() > 0, "reader onChange invoked");

    // Reader attempts to write -> server rejects with forbidden and does NOT mutate server or writer!
    reader.update((d) => {
      d.votes.increment(100);
    });
    assert(
      await waitUntil(
        () => readerErrors.codes.update((c) => c.includes("forbidden")),
        3000,
      ),
      "server rejected reader's delta with forbidden error",
    );
    await sleep(80);
    assert(
      writer.read((d) => d.votes.value) === 7,
      "writer must not receive rejected read-only edit",
    );
    const serverState = await sync.getState("doc-auth");
    assert(serverState !== null, "server state exists");
    try {
      const restored = CollabDoc.from("check", serverState!);
      assert(
        restored.votes.value === 7,
        "server state must not be mutated by read-only client",
      );
    } catch (e) {
      assert(false, e.message);
    }

    writer.close();
    reader.close();
    deniedClient.close();
    await writer.finished;
    await reader.finished;
    await deniedClient.finished;
    server.stop();
    await server.finished;
  },
  { timeout: 30_000, leaks: false },
);

test(
  "client reconnects in the background after disconnect, keeps its replica id, and catches up",
  async () => {
    const sync = new SyncServer<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
    );

    let app = new Router();
    sync.mount(app, "/docs/:docId");
    const server = await startServer(app.handler());
    const url = `ws://127.0.0.1:${server.port}/docs/doc-reconn`;

    const statuses = shared({ list: new Lock<SyncStatus[]>([]) });
    const st = statuses.clone();

    const clientA = await connectDocument<CollabDoc>(
      url.clone(),
      (r: string) => new CollabDoc(r),
      {
        reconnectDelayMs: 30,
        maxReconnectDelayMs: 120,
        onStatus: (s: SyncStatus) => {
          st.list.update((arr) => {
            arr.push(s);
          });
        },
      },
    );
    const clientB = await connectDocument<CollabDoc>(
      url.clone(),
      (r: string) => new CollabDoc(r),
      {
        reconnectDelayMs: 30,
        maxReconnectDelayMs: 120,
      },
    );

    const originalReplica = clientA.replica;
    assert(await clientA.waitForStatus("connected", 3000), "clientA initial connect");
    assert(await clientB.waitForStatus("connected", 3000), "clientB initial connect");

    clientA.update((d) => {
      try {
        d.body.insert(0, "start");
      } catch (e) {
        assert(false, e.message);
      }
    });
    assert(await clientA.waitForSync(3000), "initial edit synced");
    assert(
      await waitUntil(() => clientB.read((d) => d.body.toString()) === "start", 3000),
      "clientB received initial edit",
    );

    // Force-disconnect all peers on doc-reconn to simulate a network drop.
    sync.disconnectAll("doc-reconn");

    // Wait until clientA notices disconnect (reconnecting) and reconnects.
    assert(
      await waitUntil(
        () => statuses.list.update((arr) => arr.includes("reconnecting")),
        3000,
      ),
      "clientA entered reconnecting state",
    );

    // Make edits on both clients around the reconnect window.
    clientA.update((d) => {
      d.views.increment(10);
      d.meta.set("a", "offline-edit");
    });
    clientB.update((d) => {
      d.views.increment(20);
      d.meta.set("b", "concurrent-edit");
    });

    assert(await clientA.waitForStatus("connected", 3000), "clientA reconnected");
    assert(await clientB.waitForStatus("connected", 3000), "clientB reconnected");
    assert(await clientA.waitForSync(3000), "clientA synced after reconnect");
    assert(await clientB.waitForSync(3000), "clientB synced after reconnect");

    assert(
      await waitUntil(
        () =>
          clientA.read((d) => d.views.value) === 30 &&
          clientB.read((d) => d.views.value) === 30 &&
          clientA.read((d) => d.meta.get("b")) === "concurrent-edit" &&
          clientB.read((d) => d.meta.get("a")) === "offline-edit",
        3000,
      ),
      "both clients caught up and converged after reconnect",
    );

    assert(
      clientA.replica === originalReplica,
      "clientA kept the same random replica id across reconnect",
    );

    clientA.close();
    clientB.close();
    await clientA.finished;
    await clientB.finished;
    assert(clientA.status === "closed", "clientA closed");
    server.stop();
    await server.finished;
  },
  { timeout: 30_000, leaks: false },
);

// Custom DocStore verifying SyncServer loads persisted state from any DocStore implementation.
class RecordingStore {
  #inner: MemoryDocStore;
  #counts: shared<{ saves: Atomic<i64>; loads: Atomic<i64> }>;

  constructor() {
    this.#inner = new MemoryDocStore();
    this.#counts = shared({
      saves: new Atomic<i64>(0),
      loads: new Atomic<i64>(0),
    });
  }

  async load(docId: string): Promise<DocState | null> {
    this.#counts.loads.add(1);
    return await this.#inner.load(docId);
  }

  async save(docId: string, state: DocState): Promise<void> {
    this.#counts.saves.add(1);
    await this.#inner.save(docId, state);
  }

  async delete(docId: string): Promise<void> {
    await this.#inner.delete(docId);
  }

  get saves(): i64 {
    return this.#counts.saves.load();
  }

  get loads(): i64 {
    return this.#counts.loads.load();
  }

  clone(): RecordingStore {
    let copy = new RecordingStore();
    copy.#inner = this.#inner.clone();
    copy.#counts = this.#counts.clone();
    return copy;
  }
}

test(
  "custom DocStore persists state across SyncServer restarts",
  async () => {
    const store = new RecordingStore();

    // First server instance writes and persists state.
    const sync1 = SyncServer.withStore<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
      store.clone(),
    );
    let app1 = new Router();
    sync1.mount(app1, "/docs/:docId");
    const server1 = await startServer(app1.handler());

    const c1 = await connectDocument<CollabDoc>(
      `ws://127.0.0.1:${server1.port}/docs/persisted`,
      (r: string) => new CollabDoc(r),
    );
    assert(await c1.waitForStatus("connected", 3000), "c1 connected");
    c1.update((d) => {
      try {
        d.body.insert(0, "saved-text");
      } catch (e) {
        assert(false, e.message);
      }
      d.votes.increment(9);
    });
    assert(await c1.waitForSync(3000), "c1 synced");
    assert(store.saves >= 1, "custom DocStore.save was called");
    c1.close();
    await c1.finished;
    server1.stop();
    await server1.finished;

    // Brand-new SyncServer sharing the same store loads persisted state for a fresh client.
    const sync2 = SyncServer.withStore<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
      store.clone(),
    );
    let app2 = new Router();
    sync2.mount(app2, "/docs/:docId");
    const server2 = await startServer(app2.handler());

    const c2 = await connectDocument<CollabDoc>(
      `ws://127.0.0.1:${server2.port}/docs/persisted`,
      (r: string) => new CollabDoc(r),
    );
    assert(await c2.waitForStatus("connected", 3000), "c2 connected");
    assert(
      await waitUntil(
        () =>
          c2.read((d) => d.body.toString()) === "saved-text" &&
          c2.read((d) => d.votes.value) === 9,
        3000,
      ),
      "fresh server restored document from custom DocStore",
    );
    assert(store.loads >= 2, "custom DocStore.load was called on restart");

    c2.close();
    await c2.finished;
    server2.stop();
    await server2.finished;
  },
  { timeout: 30_000, leaks: false },
);

test(
  "sync server handles router-metacharacter paths safely and reports malformed JSON and invalid deltas",
  async () => {
    const sync = new SyncServer<CollabDoc>(
      (r: string) => new CollabDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
    );
    let app = new Router();
    sync.mount(app, "/docs/:docId");
    const server = await startServer(app.handler());

    // Path containing router metacharacters (e.g. ":a{b}") must not panic the server.
    const trickyUrl = `ws://127.0.0.1:${server.port}/docs/:a%7Bb%7D`;
    const client = await connectDocument<CollabDoc>(
      trickyUrl.clone(),
      (r: string) => new CollabDoc(r),
    );
    assert(
      await client.waitForStatus("connected", 3000),
      "client connected on path with router metacharacters",
    );
    client.update((d) => {
      d.votes.increment(2);
    });
    assert(await client.waitForSync(3000), "client synced on tricky path");
    client.close();
    await client.finished;

    // Raw WebSocket sending malformed JSON and an unknown-field delta gets structured error replies.
    const ws = new WebSocket(`ws://127.0.0.1:${server.port}/docs/err-doc`);
    try {
      await ws.opened();
    } catch (e) {
      assert(false, e.message);
    }

    ws.send("{not valid json");
    ws.send(
      `{"type":"delta","delta":{"fields":{"unknownField":{"kind":"gcounter","delta":{"counts":[]}}}}}`,
    );

    let gotInvalidMsg = false;
    let gotInvalidDelta = false;
    for await (const raw of ws) {
      if (typeof raw !== "string") continue;
      try {
        const reply = JSON.parse<SyncServerMessage>(raw);
        if (reply.type === "error") {
          if (reply.code === "invalid_message") gotInvalidMsg = true;
          if (reply.code === "invalid_delta") gotInvalidDelta = true;
        }
      } catch (e) {
        assert(false, e.message);
      }
      if (gotInvalidMsg && gotInvalidDelta) {
        ws.close(1000, "done");
        break;
      }
    }
    assert(gotInvalidMsg, "server reported invalid_message for malformed JSON");
    assert(gotInvalidDelta, "server reported invalid_delta for unknown field");

    server.stop();
    await server.finished;
  },
  { timeout: 30_000, leaks: false },
);
