// Browser and WebAssembly CRDT sync bridge: SyncBridge state machine, stateless
// dispatchBrowserSync command protocol, live interop with SyncServer and SyncClient,
// offline snapshot/delta replay, and shared page loader exports.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  type BrowserSyncReply,
  connectDocument,
  dispatchBrowserSync,
  document,
  GCounter,
  LWWMap,
  MemoryDocStore,
  PNCounter,
  type SyncAccess,
  SyncBridge,
  type SyncClientMessage,
  SyncServer,
  Text,
} from "../../src/std/modules/crdt.fsh";
import { loader } from "../../src/wasi.fsh";
import { removed, same, scratch } from "./support.fsh";

@document
class NoteDoc {
  body: Text;
  votes: PNCounter;
  views: GCounter;
  meta: LWWMap<string>;
}

type NoteEdit = {
  insert?: string;
  at?: usize;
  vote?: i64;
  view?: i64;
  metaKey?: string;
  metaVal?: string;
};

type NoteView = {
  body: string;
  votes: i64;
  views: i64;
  author: string;
};

function applyNoteEdit(doc: Mut<NoteDoc>, editJson: string): void throws Error {
  let edit: NoteEdit = {};
  try {
    edit = JSON.parse<NoteEdit>(editJson);
  } catch (e) {
    throw new Error(e.message);
  }
  if (edit.insert !== null) {
    const pos: usize = edit.at !== null ? edit.at! : doc.body.length;
    try {
      doc.body.insert(pos, edit.insert!);
    } catch (e) {
      throw new Error(e.message);
    }
  }
  if (edit.vote !== null) {
    const delta = edit.vote!;
    if (delta >= 0) doc.votes.increment(delta);
    else doc.votes.decrement(-delta);
  }
  if (edit.view !== null && edit.view! > 0) {
    doc.views.increment(edit.view!);
  }
  if (edit.metaKey !== null && edit.metaVal !== null) {
    doc.meta.set(edit.metaKey!, edit.metaVal!);
  }
}

function readNoteView(doc: Ref<NoteDoc>): string {
  const view: NoteView = {
    body: doc.body.toString(),
    votes: doc.votes.value,
    views: doc.views.value,
    author: doc.meta.get("author") ?? "",
  };
  return JSON.stringify(view);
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

test("SyncBridge handshake, single in-flight gating, ack flush, and error handling", () => {
  let bridge = SyncBridge.create<NoteDoc>(
    (r: string) => new NoteDoc(r),
    "browser-a",
  );
  same(bridge.replica, "browser-a", "replica id preserved");
  assert(!bridge.connected, "starts disconnected");
  assert(!bridge.synced, "not synced before connect");
  assert(
    bridge.pollOutgoing() === null,
    "no outgoing frame while disconnected",
  );

  // Offline local edit before connecting.
  bridge.update((d) => {
    try {
      d.body.insert(0, "draft");
    } catch (e) {
      assert(false, e.message);
    }
    d.votes.increment(2);
  });
  assert(bridge.hasPending, "offline edit marks pending");

  // Connect produces a valid SyncClientMessage hello frame.
  const helloWire = bridge.onConnect();
  assert(bridge.connected, "connected after onConnect");
  assert(!bridge.synced, "not synced until server ack");
  let helloOk = false;
  let helloReplica = "";
  try {
    const helloParsed = JSON.parse<SyncClientMessage>(helloWire);
    if (helloParsed.type === "hello") {
      helloOk = true;
      helloReplica = helloParsed.replica;
    }
  } catch (e) {
    assert(false, e.message);
  }
  assert(helloOk, "hello frame type");
  same(helloReplica, "browser-a", "hello carries replica id");

  // Server responds with an ack showing empty server state; bridge immediately flushes offline edit.
  const emptyDoc = new NoteDoc("server");
  const ack1 = JSON.stringify({ type: "ack", seen: emptyDoc.seen() });
  const ev1 = bridge.onMessage(ack1);
  same(ev1.kind, "ack", "ack event kind");
  assert(ev1.outgoing !== null, "ack flushes pending offline delta");
  assert(bridge.inFlight, "delta is now in flight");
  assert(
    bridge.pollOutgoing() === null,
    "pollOutgoing gates while a delta is already in flight",
  );

  // Another edit while first delta is in flight stays queued until next ack.
  bridge.update((d) => {
    d.views.increment(5);
  });
  assert(bridge.pollOutgoing() === null, "still gated while in flight");

  // Apply first outgoing delta on server copy and ack back.
  let serverDoc = new NoteDoc("server");
  try {
    const sent1 = JSON.parse<SyncClientMessage>(ev1.outgoing!);
    assert(sent1.type === "delta", "first outgoing is delta");
    if (sent1.type === "delta") {
      assert(serverDoc.apply(sent1.delta), "server applies first delta");
    }
  } catch (e) {
    assert(false, e.message);
  }
  const ack2 = JSON.stringify({ type: "ack", seen: serverDoc.seen() });
  const ev2 = bridge.onMessage(ack2);
  same(ev2.kind, "ack", "second ack kind");
  assert(ev2.outgoing !== null, "second edit flushes on ack");

  // Apply second delta on server and send final ack.
  try {
    const sent2 = JSON.parse<SyncClientMessage>(ev2.outgoing!);
    if (sent2.type === "delta") {
      assert(serverDoc.apply(sent2.delta), "server applies second delta");
    }
  } catch (e) {
    assert(false, e.message);
  }
  const ack3 = JSON.stringify({ type: "ack", seen: serverDoc.seen() });
  const ev3 = bridge.onMessage(ack3);
  same(ev3.kind, "ack", "third ack kind");
  assert(ev3.outgoing === null, "no more pending edits");
  assert(bridge.synced, "bridge reports synced");
  assert(!bridge.hasPending, "no pending edits left");

  // Malformed JSON and server error frames are surfaced cleanly.
  const bad = bridge.onMessage("{not json");
  same(bad.kind, "error", "malformed frame produces error event");
  same(bad.errorCode, "invalid_message", "malformed error code");

  const forbidden = bridge.onMessage(
    JSON.stringify({ type: "error", code: "forbidden", message: "read-only" }),
  );
  same(forbidden.kind, "error", "server error event kind");
  same(forbidden.errorCode, "forbidden", "server error code");
  same(forbidden.errorMessage, "read-only", "server error message");

  bridge.onDisconnect();
  assert(!bridge.connected, "disconnected after onDisconnect");
  assert(!bridge.synced, "not synced while disconnected");
});

test("SyncBridge offline snapshot and pending delta replay preserve replica across reloads", () => {
  // Initial browser session makes an edit while offline and persists snapshot + pending delta.
  let session1 = SyncBridge.create<NoteDoc>(
    (r: string) => new NoteDoc(r),
    "browser-persist",
  );
  session1.update((d) => {
    try {
      d.body.insert(0, "offline note");
    } catch (e) {
      assert(false, e.message);
    }
    d.meta.set("author", "nate");
  });
  const savedReplica = session1.replica;
  const savedSnapshot = session1.snapshotJson();

  // Simulate another offline edit saved only as a pending delta (e.g. crash before snapshot write).
  const beforeSecond = session1.read((d) => d.seen());
  session1.update((d) => {
    d.votes.increment(9);
  });
  let pendingDeltaJson = "";
  session1.read((d) => {
    try {
      pendingDeltaJson = JSON.stringify(d.changes(beforeSecond));
    } catch (e) {
      assert(false, e.message);
    }
  });

  // Reload in a fresh SyncBridge using saved replica, snapshot, and pending delta queue.
  try {
    let session2 = SyncBridge.fromSnapshot<NoteDoc>(
      (r: string) => new NoteDoc(r),
      savedReplica,
      savedSnapshot,
    );
    assert(
      session2.applyDeltaJson(pendingDeltaJson),
      "replayed pending delta applied cleanly",
    );
    same(
      session2.replica,
      "browser-persist",
      "replica id preserved after reload",
    );
    same(
      session2.read((d) => d.body.toString()),
      "offline note",
      "text restored",
    );
    same(
      session2.read((d) => d.meta.get("author") ?? ""),
      "nate",
      "map restored",
    );
    assert(
      session2.read((d) => d.votes.value) === 9,
      "pending delta vote restored",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test(
  "SyncBridge interoperates over WebSocket with live SyncServer and native SyncClient",
  async () => {
    const store = new MemoryDocStore();
    const sync = SyncServer.withStore<NoteDoc>(
      (r: string) => new NoteDoc(r),
      async (_req: Request, _docId: string): Promise<SyncAccess> => "write",
      store.clone(),
    );
    let app = new Router();
    sync.mount(app, "/docs/:docId");
    const server = await startServer(app.handler());
    const url = `ws://127.0.0.1:${server.port}/docs/browser-room`;

    // Native SyncClient connects and makes an edit.
    const nativeClient = await connectDocument<NoteDoc>(
      url.clone(),
      (r: string) => new NoteDoc(r),
    );
    assert(
      await nativeClient.waitForStatus("connected", 3000),
      "native connected",
    );
    nativeClient.update((d) => {
      try {
        d.body.insert(0, "native");
      } catch (e) {
        assert(false, e.message);
      }
      d.votes.increment(3);
      d.meta.set("author", "server-peer");
    });
    assert(await nativeClient.waitForSync(3000), "native synced");

    // Browser-style SyncBridge makes an offline edit, then connects via host-owned WebSocket.
    let bridge = SyncBridge.create<NoteDoc>(
      (r: string) => new NoteDoc(r),
      "browser-ws-peer",
    );
    bridge.update((d) => {
      try {
        d.body.insert(0, "web");
      } catch (e) {
        assert(false, e.message);
      }
      d.views.increment(4);
    });

    let ws = new WebSocket(url.clone());
    try {
      await ws.opened();
    } catch (e) {
      assert(false, e.message);
    }
    ws.send(bridge.onConnect());

    // Pump messages until SyncBridge is synced (both directions converged).
    for await (const raw of ws) {
      if (typeof raw !== "string") continue;
      const ev = bridge.onMessage(raw);
      if (ev.outgoing !== null) {
        ws.send(ev.outgoing!);
      }
      if (bridge.synced) break;
    }

    const converged = await waitUntil(
      () =>
        nativeClient.read((d) => d.body.toString()) ===
          bridge.read((d) => d.body.toString()) &&
        nativeClient.read((d) => d.body.length) === 9 &&
        nativeClient.read((d) => d.votes.value) === 3 &&
        bridge.read((d) => d.votes.value) === 3 &&
        nativeClient.read((d) => d.views.value) === 4 &&
        bridge.read((d) => d.views.value) === 4 &&
        bridge.read((d) => d.meta.get("author") ?? "") === "server-peer",
      3000,
    );
    assert(converged, "SyncBridge and native SyncClient must converge");

    ws.close(1000, "done");
    nativeClient.close();
    await nativeClient.finished;
    server.stop();
    await server.finished;
  },
  { timeout: 30_000, leaks: false },
);

test("dispatchBrowserSync drives stateless wasm commands end-to-end", () => {
  const create = (r: string) => new NoteDoc(r);

  try {
    // 1. init
    const rInit = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({ op: "init", replica: "wasm-rep-1" }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(rInit.ok, "init ok");
    same(rInit.replica, "wasm-rep-1", "init replica");
    assert(rInit.snapshotJson.length > 0, "init snapshot populated");

    // 2. offline edit
    const rEdit = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({
          op: "edit",
          replica: "wasm-rep-1",
          snapshotJson: rInit.snapshotJson,
          editJson: JSON.stringify({
            insert: "hello",
            at: 0,
            vote: 5,
            view: 2,
            metaKey: "author",
            metaVal: "ada",
          }),
        }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(rEdit.ok, "edit ok");
    assert(rEdit.changed, "edit changed doc");
    assert(rEdit.pendingDeltaJson.length > 0, "edit produced pendingDeltaJson");
    same(
      rEdit.outgoing,
      "",
      "offline edit produces no outgoing frame without serverSeenJson",
    );

    // 3. hello
    const rHello = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({
          op: "hello",
          replica: "wasm-rep-1",
          snapshotJson: rEdit.snapshotJson,
        }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(rHello.ok, "hello ok");
    assert(
      rHello.outgoing.includes('"type":"hello"'),
      "hello outgoing message",
    );

    // 4. receive server ack -> flushes offline edit
    const serverDoc = new NoteDoc("server");
    const rAck = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({
          op: "receive",
          replica: "wasm-rep-1",
          snapshotJson: rEdit.snapshotJson,
          rawMessage: JSON.stringify({ type: "ack", seen: serverDoc.seen() }),
        }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(rAck.ok, "receive ack ok");
    same(rAck.eventKind, "ack", "event kind is ack");
    assert(
      rAck.outgoing.includes('"type":"delta"'),
      "ack flushes offline edit delta",
    );
    assert(rAck.serverSeenJson.length > 0, "serverSeenJson recorded");

    // 5. merge replays pendingDeltaJson onto a fresh doc
    const rMerge = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({
          op: "merge",
          replica: "wasm-rep-2",
          deltaJson: rEdit.pendingDeltaJson,
        }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(rMerge.ok && rMerge.changed, "merge applied pending delta");
    const view = JSON.parse<NoteView>(rMerge.valueJson);
    same(view.body, "hello", "merged text body");
    assert(view.votes === 5, "merged votes");
    assert(view.views === 2, "merged views");
    same(view.author, "ada", "merged author");

    // 6. error handling: invalid JSON and unknown op
    const badJson = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(create, "{bad", applyNoteEdit, readNoteView),
    );
    assert(!badJson.ok, "invalid json returns ok=false");
    same(badJson.errorCode, "invalid_command", "invalid command code");

    const unknownOp = JSON.parse<BrowserSyncReply>(
      dispatchBrowserSync<NoteDoc>(
        create,
        JSON.stringify({ op: "bogus", replica: "r1" }),
        applyNoteEdit,
        readNoteView,
      ),
    );
    assert(!unknownOp.ok, "unknown op returns ok=false");
    same(unknownOp.errorCode, "unknown_op", "unknown op code");
  } catch (e) {
    assert(false, e.message);
  }
});

test("shared browser page loader exports run and CRDT browser sync APIs with valid JS syntax", () => {
  const script = loader("doc.wasm");
  assert(script.includes("export async function run("), "exports run");
  assert(
    script.includes("export class MemoryCrdtStorage"),
    "exports MemoryCrdtStorage",
  );
  assert(
    script.includes("export function createIndexedDbStorage("),
    "exports createIndexedDbStorage",
  );
  assert(
    script.includes("export function createWasmComponentDriver("),
    "exports createWasmComponentDriver",
  );
  assert(
    script.includes("export async function connectCrdt("),
    "exports connectCrdt",
  );

  // Verify the emitted ES module parses cleanly under Node.
  const dir = scratch("fish-crdt-loader-");
  const file = join(dir, "doc.mjs");
  try {
    writeFileSync(file, script);
  } catch (e) {
    assert(false, e.message);
  }
  const check = spawnSync("node", ["--check", file], { cwd: dir });
  assert((check.status ?? -1) === 0, "node --check passed on emitted loader");
  removed(dir);
});
