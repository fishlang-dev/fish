import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import test from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");

// Extract the shared browser loader directly from src/wasi.fsh so these tests exercise
// the exact JavaScript emitted by `fishc build --target browser`.
async function loadSharedBrowserLoader() {
  const src = readFileSync(join(REPO_ROOT, "src", "wasi.fsh"), "utf8");
  const extractRaw = (name) => {
    const marker = `const ${name} = String.raw\``;
    const start = src.indexOf(marker);
    assert(start >= 0, `missing ${name} in src/wasi.fsh`);
    const bodyStart = start + marker.length;
    const end = src.indexOf("`;", bodyStart);
    assert(end >= 0, `unterminated ${name} in src/wasi.fsh`);
    return src.slice(bodyStart, end);
  };
  const callsMatch = src.match(/export const WASI_CALLS = (\[[\s\S]*?\]);/);
  assert(callsMatch, "missing WASI_CALLS in src/wasi.fsh");
  const calls = JSON.parse(callsMatch[1].replace(/,\s*\]/, "]"));
  const code =
    extractRaw("LOADER")
      .replace("__FISH_MODULE__", JSON.stringify("doc.wasm"))
      .replace("__WASI_CALLS__", JSON.stringify(calls)) +
    extractRaw("CRDT_CLIENT");

  const dir = mkdtempSync(join(tmpdir(), "fish-crdt-browser-js-"));
  const file = join(dir, "loader.mjs");
  writeFileSync(file, code, "utf8");
  const mod = await import(pathToFileURL(file).href);
  return { mod, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

// Spec-faithful in-memory IndexedDB mock for testing createIndexedDbStorage in Node.
function createMockIndexedDB() {
  const dbs = new Map();

  function makeReq(executor) {
    const req = {
      result: undefined,
      error: null,
      onsuccess: null,
      onerror: null,
      onupgradeneeded: null,
    };
    queueMicrotask(() => {
      try {
        executor(req);
      } catch (err) {
        req.error = err;
        if (req.onerror) req.onerror({ target: req });
      }
    });
    return req;
  }

  return {
    open(name, version = 1) {
      return makeReq((req) => {
        let entry = dbs.get(name);
        let needsUpgrade = false;
        if (!entry) {
          entry = { name, version, stores: new Map() };
          dbs.set(name, entry);
          needsUpgrade = true;
        } else if (version > entry.version) {
          entry.version = version;
          needsUpgrade = true;
        }

        const db = {
          name,
          version: entry.version,
          closed: false,
          objectStoreNames: {
            contains: (s) => entry.stores.has(s),
          },
          createObjectStore(storeName, opts = {}) {
            const storeData = {
              keyPath: opts.keyPath,
              autoIncrement: !!opts.autoIncrement,
              nextId: 1,
              records: new Map(),
              indexes: new Map(),
            };
            entry.stores.set(storeName, storeData);
            return {
              createIndex(idxName, keyPath) {
                storeData.indexes.set(idxName, { keyPath });
              },
            };
          },
          transaction(storeName, _mode) {
            const storeData = entry.stores.get(storeName);
            if (!storeData) throw new Error(`Unknown store: ${storeName}`);
            const tx = {
              oncomplete: null,
              onerror: null,
              onabort: null,
              error: null,
              _pending: 0,
              _scheduled: false,
              _scheduleDone() {
                if (this._scheduled) return;
                this._scheduled = true;
                queueMicrotask(() => {
                  this._scheduled = false;
                  if (this._pending === 0 && this.oncomplete) this.oncomplete();
                });
              },
              objectStore() {
                const runOp = (fn) => {
                  tx._pending++;
                  return makeReq((r) => {
                    try {
                      r.result = fn();
                      if (r.onsuccess) r.onsuccess({ target: r });
                    } finally {
                      tx._pending--;
                      if (tx._pending === 0) tx._scheduleDone();
                    }
                  });
                };
                return {
                  get: (key) => runOp(() => storeData.records.get(key)),
                  put: (val) =>
                    runOp(() => {
                      const k = val[storeData.keyPath];
                      storeData.records.set(k, structuredClone(val));
                      return k;
                    }),
                  add: (val) =>
                    runOp(() => {
                      const copy = structuredClone(val);
                      let k = copy[storeData.keyPath];
                      if (k === undefined && storeData.autoIncrement) {
                        k = storeData.nextId++;
                        copy[storeData.keyPath] = k;
                      }
                      storeData.records.set(k, copy);
                      return k;
                    }),
                  delete: (key) =>
                    runOp(() => {
                      storeData.records.delete(key);
                    }),
                  index(idxName) {
                    const idx = storeData.indexes.get(idxName);
                    if (!idx) throw new Error(`Unknown index: ${idxName}`);
                    return {
                      getAll: (query) =>
                        runOp(() => {
                          const out = [];
                          for (const rec of storeData.records.values()) {
                            if (rec[idx.keyPath] === query) out.push(structuredClone(rec));
                          }
                          return out;
                        }),
                      getAllKeys: (query) =>
                        runOp(() => {
                          const out = [];
                          for (const [k, rec] of storeData.records.entries()) {
                            if (rec[idx.keyPath] === query) out.push(k);
                          }
                          return out;
                        }),
                    };
                  },
                };
              },
            };
            return tx;
          },
          close() {
            this.closed = true;
          },
        };

        req.result = db;
        if (needsUpgrade && req.onupgradeneeded) {
          req.onupgradeneeded({ target: req });
        }
        if (req.onsuccess) req.onsuccess({ target: req });
      });
    },
  };
}

// Reference CRDT counter+notes state machine matching Fish's SyncClientMessage / SyncServerMessage
// wire format and dispatchBrowserSync command/reply contract.
function createCrdtWasmSimulator() {
  function emptyState() {
    return { counts: {}, notes: {} };
  }
  function parseState(json) {
    if (!json) return emptyState();
    return JSON.parse(json);
  }
  function stateSeen(state) {
    return { counts: { ...state.counts }, notes: Object.keys(state.notes).sort() };
  }
  function computeDelta(state, since) {
    const counts = {};
    for (const [r, v] of Object.entries(state.counts)) {
      if (!since || (since.counts[r] ?? 0) < v) counts[r] = v;
    }
    const notes = {};
    for (const [id, text] of Object.entries(state.notes)) {
      if (!since || !(since.notes ?? []).includes(id)) notes[id] = text;
    }
    const empty = Object.keys(counts).length === 0 && Object.keys(notes).length === 0;
    return empty ? null : { counts, notes };
  }
  function mergeDelta(state, delta) {
    let changed = false;
    for (const [r, v] of Object.entries(delta.counts ?? {})) {
      if ((state.counts[r] ?? 0) < v) {
        state.counts[r] = v;
        changed = true;
      }
    }
    for (const [id, text] of Object.entries(delta.notes ?? {})) {
      if (state.notes[id] !== text) {
        state.notes[id] = text;
        changed = true;
      }
    }
    return changed;
  }
  function viewOf(state) {
    const total = Object.values(state.counts).reduce((a, b) => a + b, 0);
    const notes = Object.keys(state.notes)
      .sort()
      .map((k) => state.notes[k]);
    return JSON.stringify({ total, notes });
  }

  return {
    async invoke(cmd) {
      const state = parseState(cmd.snapshotJson);
      const serverSeen = cmd.serverSeenJson ? JSON.parse(cmd.serverSeenJson) : null;
      const baseReply = {
        ok: true,
        replica: cmd.replica,
        snapshotJson: JSON.stringify(state),
        serverSeenJson: serverSeen ? JSON.stringify(serverSeen) : "",
        outgoing: "",
        pendingDeltaJson: "",
        changed: false,
        eventKind: "",
        errorCode: "",
        errorMessage: "",
        valueJson: viewOf(state),
      };

      if (cmd.op === "init" || cmd.op === "read") {
        return baseReply;
      }
      if (cmd.op === "hello") {
        return {
          ...baseReply,
          serverSeenJson: "",
          outgoing: JSON.stringify({
            type: "hello",
            replica: cmd.replica,
            seen: stateSeen(state),
          }),
        };
      }
      if (cmd.op === "merge") {
        const delta = JSON.parse(cmd.deltaJson);
        const changed = mergeDelta(state, delta);
        return {
          ...baseReply,
          changed,
          snapshotJson: JSON.stringify(state),
          valueJson: viewOf(state),
        };
      }
      if (cmd.op === "edit") {
        const before = stateSeen(state);
        const edit = JSON.parse(cmd.editJson);
        if (edit.inc) {
          state.counts[cmd.replica] = (state.counts[cmd.replica] ?? 0) + edit.inc;
        }
        if (edit.note) {
          const seq = Object.keys(state.notes).filter((k) => k.startsWith(cmd.replica + ":")).length + 1;
          state.notes[`${cmd.replica}:${seq}`] = edit.note;
        }
        const editDelta = computeDelta(state, before);
        const outgoingDelta = serverSeen ? computeDelta(state, serverSeen) : null;
        return {
          ...baseReply,
          changed: editDelta !== null,
          pendingDeltaJson: editDelta ? JSON.stringify(editDelta) : "",
          outgoing: outgoingDelta ? JSON.stringify({ type: "delta", delta: outgoingDelta }) : "",
          snapshotJson: JSON.stringify(state),
          valueJson: viewOf(state),
        };
      }
      if (cmd.op === "receive") {
        const msg = JSON.parse(cmd.rawMessage);
        if (msg.type === "delta") {
          const changed = mergeDelta(state, msg.delta);
          return {
            ...baseReply,
            eventKind: "delta",
            changed,
            snapshotJson: JSON.stringify(state),
            valueJson: viewOf(state),
          };
        }
        if (msg.type === "ack") {
          const nextSeen = msg.seen;
          const nextDelta = computeDelta(state, nextSeen);
          return {
            ...baseReply,
            eventKind: "ack",
            serverSeenJson: JSON.stringify(nextSeen),
            outgoing: nextDelta ? JSON.stringify({ type: "delta", delta: nextDelta }) : "",
            snapshotJson: JSON.stringify(state),
            valueJson: viewOf(state),
          };
        }
        return {
          ...baseReply,
          eventKind: "error",
          errorCode: msg.code ?? "error",
          errorMessage: msg.message ?? "",
        };
      }
      return {
        ...baseReply,
        ok: false,
        errorCode: "unknown_op",
        errorMessage: `unknown op ${cmd.op}`,
      };
    },
  };
}

// In-memory WebSocket broker implementing the exact SyncServer protocol for deterministic tests.
function createMockSyncBroker(options = {}) {
  const rooms = new Map();
  let nextRejectCode = options.rejectCode ?? null;
  let online = true;
  const activeSockets = new Set();

  function getRoom(url) {
    let room = rooms.get(url);
    if (!room) {
      room = {
        state: { counts: {}, notes: {} },
        peers: new Set(),
      };
      rooms.set(url, room);
    }
    return room;
  }

  function seenOf(state) {
    return { counts: { ...state.counts }, notes: Object.keys(state.notes).sort() };
  }

  function diff(state, since) {
    const counts = {};
    for (const [r, v] of Object.entries(state.counts)) {
      if (!since || (since.counts[r] ?? 0) < v) counts[r] = v;
    }
    const notes = {};
    for (const [id, text] of Object.entries(state.notes)) {
      if (!since || !(since.notes ?? []).includes(id)) notes[id] = text;
    }
    return Object.keys(counts).length === 0 && Object.keys(notes).length === 0
      ? null
      : { counts, notes };
  }

  function apply(state, delta) {
    let changed = false;
    for (const [r, v] of Object.entries(delta.counts ?? {})) {
      if ((state.counts[r] ?? 0) < v) {
        state.counts[r] = v;
        changed = true;
      }
    }
    for (const [id, text] of Object.entries(delta.notes ?? {})) {
      if (state.notes[id] !== text) {
        state.notes[id] = text;
        changed = true;
      }
    }
    return changed;
  }

  class MockWebSocket {
    constructor(url) {
      this.url = url;
      this.readyState = 0;
      this.onopen = null;
      this.onmessage = null;
      this.onclose = null;
      this.onerror = null;
      this._room = getRoom(url);
      activeSockets.add(this);

      queueMicrotask(() => {
        if (this.readyState === 3) return;
        if (nextRejectCode !== null) {
          this.readyState = 3;
          activeSockets.delete(this);
          if (this.onclose) this.onclose({ code: nextRejectCode, reason: "Forbidden" });
          return;
        }
        if (!online) {
          this.readyState = 3;
          activeSockets.delete(this);
          if (this.onclose) this.onclose({ code: 1006, reason: "Offline" });
          return;
        }
        this.readyState = 1;
        this._room.peers.add(this);
        if (this.onopen) this.onopen({});
      });
    }

    send(raw) {
      if (this.readyState !== 1) return;
      const msg = JSON.parse(raw);
      queueMicrotask(() => {
        if (this.readyState !== 1) return;
        if (msg.type === "hello") {
          const d = diff(this._room.state, msg.seen);
          if (d && this.onmessage) {
            this.onmessage({ data: JSON.stringify({ type: "delta", delta: d }) });
          }
          if (this.onmessage) {
            this.onmessage({
              data: JSON.stringify({ type: "ack", seen: seenOf(this._room.state) }),
            });
          }
        } else if (msg.type === "delta") {
          const changed = apply(this._room.state, msg.delta);
          if (changed) {
            const wire = JSON.stringify({ type: "delta", delta: msg.delta });
            for (const peer of this._room.peers) {
              if (peer !== this && peer.readyState === 1 && peer.onmessage) {
                peer.onmessage({ data: wire });
              }
            }
          }
          if (this.onmessage) {
            this.onmessage({
              data: JSON.stringify({ type: "ack", seen: seenOf(this._room.state) }),
            });
          }
        }
      });
    }

    close(code = 1000, reason = "") {
      if (this.readyState === 3) return;
      this.readyState = 3;
      this._room.peers.delete(this);
      activeSockets.delete(this);
      queueMicrotask(() => {
        if (this.onclose) this.onclose({ code, reason });
      });
    }
  }

  return {
    WebSocket: MockWebSocket,
    setOnline(val) {
      online = val;
    },
    setRejectCode(code) {
      nextRejectCode = code;
    },
    dropAll(code = 1006, reason = "Dropped") {
      for (const ws of [...activeSockets]) ws.close(code, reason);
    },
    roomState(url) {
      return getRoom(url).state;
    },
  };
}

test("createIndexedDbStorage persists replica id, snapshots, and per-doc pending deltas", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const idb = createMockIndexedDB();
    const store1 = mod.createIndexedDbStorage({ indexedDB: idb, dbName: "test-crdt" });

    assert.equal(await store1.getReplica("doc-a"), null);
    await store1.setReplica("doc-a", "r_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    await store1.setReplica("doc-b", "r_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
    await store1.saveSnapshot("doc-a", '{"v":1}');
    await store1.appendPendingDelta("doc-a", '{"seq":1}');
    await store1.appendPendingDelta("doc-a", '{"seq":2}');
    await store1.appendPendingDelta("doc-b", '{"seq":99}');
    await store1.close();

    // Reopen a fresh storage handle against the same IndexedDB instance.
    const store2 = mod.createIndexedDbStorage({ indexedDB: idb, dbName: "test-crdt" });
    assert.equal(await store2.getReplica("doc-a"), "r_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    assert.equal(await store2.getReplica("doc-b"), "r_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
    assert.equal(await store2.loadSnapshot("doc-a"), '{"v":1}');
    assert.deepEqual(await store2.listPendingDeltas("doc-a"), ['{"seq":1}', '{"seq":2}']);
    assert.deepEqual(await store2.listPendingDeltas("doc-b"), ['{"seq":99}']);

    // Clearing doc-a pending deltas leaves doc-b untouched.
    await store2.clearPendingDeltas("doc-a");
    assert.deepEqual(await store2.listPendingDeltas("doc-a"), []);
    assert.deepEqual(await store2.listPendingDeltas("doc-b"), ['{"seq":99}']);
    await store2.close();
  } finally {
    cleanup();
  }
});

test("connectCrdt persists offline edits and stable replica id in IndexedDB, then replays on reconnect", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const idb = createMockIndexedDB();
    const broker = createMockSyncBroker();
    broker.setOnline(false);

    // First page load while offline: replica id is generated and saved, edits queue in IndexedDB.
    const storage1 = mod.createIndexedDbStorage({ indexedDB: idb, dbName: "offline-test" });
    const client1 = await mod.connectCrdt({
      url: "ws://local/docs/room-1",
      docId: "room-1",
      driver: createCrdtWasmSimulator(),
      storage: storage1,
      WebSocket: broker.WebSocket,
      autoConnect: false,
    });
    const firstReplica = client1.replica;
    assert.match(firstReplica, /^r_[0-9a-f]{32}$/);
    assert.equal(client1.status, "offline");

    await client1.edit({ inc: 2, note: "offline-1" });
    await client1.edit({ inc: 3, note: "offline-2" });
    assert.deepEqual(client1.value, { total: 5, notes: ["offline-1", "offline-2"] });
    assert.equal((await storage1.listPendingDeltas("room-1")).length, 2);
    client1.close();
    await storage1.close();

    // Simulate a second page load (tab closed and reopened): same replica id, edits restored,
    // network returns, and queued offline edits flush to the server.
    broker.setOnline(true);
    const storage2 = mod.createIndexedDbStorage({ indexedDB: idb, dbName: "offline-test" });
    const client2 = await mod.connectCrdt({
      url: "ws://local/docs/room-1",
      docId: "room-1",
      driver: createCrdtWasmSimulator(),
      storage: storage2,
      WebSocket: broker.WebSocket,
      reconnectDelayMs: 20,
      maxReconnectDelayMs: 80,
    });
    assert.equal(client2.replica, firstReplica, "replica id must remain stable across reloads");
    assert.deepEqual(client2.value, { total: 5, notes: ["offline-1", "offline-2"] });

    assert.equal(await client2.waitForStatus("connected", 2000), true);
    assert.equal(await client2.waitForSync(2000), true);

    // Server received all offline edits and IndexedDB pending queue is now empty.
    assert.equal(broker.roomState("ws://local/docs/room-1").counts[firstReplica], 5);
    assert.deepEqual(await storage2.listPendingDeltas("room-1"), []);

    client2.close();
    await storage2.close();
  } finally {
    cleanup();
  }
});

test("two browser CRDT clients edit concurrently, survive disconnects, and converge", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const broker = createMockSyncBroker();
    const url = "ws://local/docs/shared-room";
    const aChanges = [];
    const bChanges = [];

    const clientA = await mod.connectCrdt({
      url,
      docId: "shared-room",
      driver: createCrdtWasmSimulator(),
      storage: new mod.MemoryCrdtStorage(),
      WebSocket: broker.WebSocket,
      reconnectDelayMs: 15,
      maxReconnectDelayMs: 60,
      onChange: (ev) => aChanges.push(ev.source),
    });
    const clientB = await mod.connectCrdt({
      url,
      docId: "shared-room",
      driver: createCrdtWasmSimulator(),
      storage: new mod.MemoryCrdtStorage(),
      WebSocket: broker.WebSocket,
      reconnectDelayMs: 15,
      maxReconnectDelayMs: 60,
      onChange: (ev) => bChanges.push(ev.source),
    });

    assert.notEqual(clientA.replica, clientB.replica);
    assert.equal(await clientA.waitForSync(2000), true);
    assert.equal(await clientB.waitForSync(2000), true);

    // Drop the connection temporarily while both clients edit offline.
    broker.setOnline(false);
    broker.dropAll(1006, "network blip");
    assert.equal(await clientA.waitForStatus("reconnecting", 2000), true);
    assert.equal(await clientB.waitForStatus("reconnecting", 2000), true);

    await clientA.edit({ inc: 4, note: "from-a" });
    await clientB.edit({ inc: 6, note: "from-b" });

    // Restore network: both reconnect and converge.
    broker.setOnline(true);
    assert.equal(await clientA.waitForStatus("connected", 2000), true);
    assert.equal(await clientB.waitForStatus("connected", 2000), true);
    assert.equal(await clientA.waitForSync(2000), true);
    assert.equal(await clientB.waitForSync(2000), true);

    // Allow remote broadcasts to settle through the async queue.
    const deadline = Date.now() + 2000;
    while (
      Date.now() < deadline &&
      (clientA.value.total !== 10 || clientB.value.total !== 10)
    ) {
      await new Promise((r) => setTimeout(r, 10));
    }

    assert.equal(clientA.value.total, 10);
    assert.equal(clientB.value.total, 10);
    assert.deepEqual([...clientA.value.notes].sort(), ["from-a", "from-b"]);
    assert.deepEqual([...clientB.value.notes].sort(), ["from-a", "from-b"]);
    assert(aChanges.includes("local") && aChanges.includes("remote"));
    assert(bChanges.includes("local") && bChanges.includes("remote"));

    clientA.close();
    clientB.close();
  } finally {
    cleanup();
  }
});

test("connectCrdt stops reconnecting on 4403 Forbidden and reports error", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const broker = createMockSyncBroker({ rejectCode: 4403 });
    const errors = [];
    const client = await mod.connectCrdt({
      url: "ws://local/docs/secret",
      docId: "secret",
      driver: createCrdtWasmSimulator(),
      storage: new mod.MemoryCrdtStorage(),
      WebSocket: broker.WebSocket,
      reconnectDelayMs: 10,
      onError: (code, msg) => errors.push({ code, msg }),
    });
    assert.equal(await client.waitForStatus("closed", 2000), true);
    assert.equal(errors.length, 1);
    assert.equal(errors[0].code, "forbidden");
  } finally {
    cleanup();
  }
});

test("createWasmComponentDriver pumps JSON commands through the shared run() loader", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const seenCommands = [];
    const driver = mod.createWasmComponentDriver({
      async run({ stdin, stdout }) {
        const cmd = JSON.parse(new TextDecoder().decode(stdin));
        seenCommands.push(cmd);
        stdout(
          JSON.stringify({
            ok: true,
            replica: cmd.replica,
            snapshotJson: '{"ok":true}',
            serverSeenJson: "",
            outgoing: "",
            pendingDeltaJson: "",
            changed: false,
            eventKind: "",
            errorCode: "",
            errorMessage: "",
            valueJson: '{"hello":"wasm"}',
          }),
        );
        return 0;
      },
    });
    const reply = await driver.invoke({ op: "init", replica: "r_1234", snapshotJson: "" });
    assert.equal(reply.ok, true);
    assert.equal(reply.replica, "r_1234");
    assert.equal(seenCommands.length, 1);
    assert.equal(seenCommands[0].op, "init");
  } finally {
    cleanup();
  }
});

test("ack with pending outgoing arriving as socket closes preserves pending deltas and does not resolve waitForSync", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const storage = new mod.MemoryCrdtStorage();
    const baseDriver = createCrdtWasmSimulator();
    let releaseReceive = null;
    let receiveStarted = null;
    const receiveStartedPromise = new Promise((r) => {
      receiveStarted = r;
    });

    const slowDriver = {
      async invoke(cmd) {
        if (cmd.op === "receive") {
          receiveStarted();
          await new Promise((r) => {
            releaseReceive = r;
          });
        }
        return await baseDriver.invoke(cmd);
      },
    };

    let createdWs = null;
    class ControlledWebSocket {
      constructor(url) {
        this.url = url;
        this.readyState = 0;
        this.sent = [];
        this.onopen = null;
        this.onmessage = null;
        this.onclose = null;
        this.onerror = null;
        createdWs = this;
        queueMicrotask(() => {
          if (this.readyState !== 0) return;
          this.readyState = 1;
          if (this.onopen) this.onopen({});
        });
      }
      send(data) {
        this.sent.push(data);
      }
      close(code = 1000, reason = "") {
        this.readyState = 3;
        if (this.onclose) this.onclose({ code, reason });
      }
    }

    const client = await mod.connectCrdt({
      url: "ws://local/docs/race-room",
      docId: "race-room",
      driver: slowDriver,
      storage,
      WebSocket: ControlledWebSocket,
      autoConnect: false,
    });

    // Make an offline edit so pending deltas exist in storage.
    await client.edit({ inc: 7, note: "unsent-edit" });
    assert.equal((await storage.listPendingDeltas("race-room")).length, 1);

    // Connect and wait for the initial hello frame.
    client.connect();
    assert.equal(await client.waitForStatus("connected", 1000), true);
    const syncPromise = client.waitForSync(150);

    // Deliver a server ack for empty state (so reply.outgoing is non-empty), then drop the
    // socket while the async wasm receive call is mid-flight.
    createdWs.onmessage({
      data: JSON.stringify({ type: "ack", seen: { counts: {}, notes: [] } }),
    });
    await receiveStartedPromise;
    createdWs.readyState = 3;
    releaseReceive();

    // Pending delta must NOT be cleared and waitForSync must NOT resolve true.
    assert.equal(await syncPromise, false);
    assert.equal(client.synced, false);
    assert.equal((await storage.listPendingDeltas("race-room")).length, 1);

    client.close();
  } finally {
    cleanup();
  }
});

test("4403 terminal close settles waiting waitForSync and waitForStatus promises immediately", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const broker = createMockSyncBroker({ rejectCode: 4403 });
    const client = await mod.connectCrdt({
      url: "ws://local/docs/secret-waiters",
      docId: "secret-waiters",
      driver: createCrdtWasmSimulator(),
      storage: new mod.MemoryCrdtStorage(),
      WebSocket: broker.WebSocket,
      reconnectDelayMs: 10,
    });
    const [syncOk, connectedOk] = await Promise.all([
      client.waitForSync(5000),
      client.waitForStatus("connected", 5000),
    ]);
    assert.equal(syncOk, false);
    assert.equal(connectedOk, false);
    assert.equal(client.status, "closed");
  } finally {
    cleanup();
  }
});

test("createIndexedDbStorage retries open after a transient failure", async () => {
  const { mod, cleanup } = await loadSharedBrowserLoader();
  try {
    const realMock = createMockIndexedDB();
    let attempts = 0;
    const flakyIdb = {
      open(name, version) {
        attempts++;
        if (attempts === 1) {
          const req = { result: undefined, error: new Error("transient"), onsuccess: null, onerror: null, onupgradeneeded: null };
          queueMicrotask(() => {
            if (req.onerror) req.onerror({ target: req });
          });
          return req;
        }
        return realMock.open(name, version);
      },
    };
    const storage = mod.createIndexedDbStorage({ indexedDB: flakyIdb, dbName: "retry-db" });
    await assert.rejects(() => storage.getReplica("doc-1"), /transient/);
    await storage.setReplica("doc-1", "r_retry");
    assert.equal(await storage.getReplica("doc-1"), "r_retry");
    assert.equal(attempts, 2);
    await storage.close();
  } finally {
    cleanup();
  }
});
